#include "ramulator_io.h"
#include "ramulator/base/config.h"
#include "ramulator/base/factory.h"
#include "ramulator/base/request.h"
#include "ramulator/frontend/i_frontend.h"
#include "ramulator/memory_system/i_memory_system.h"
#include "ramulator/controller/addr_mapper/i_addr_mapper.h"
#include "ramulator/controller/addr_mapper/addr_mapper_base.h"
#include <array>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <deque>
#include <fstream>
#include <string>
#include <algorithm>
#include <cstring>
#include <memory>
#include <stdexcept>
#include <unordered_map>
#include <unordered_set>

// Stack channels consume address bits [8:5]. Stripe the pseudochannel next,
// then bank groups/banks: consecutive bursts expose bank parallelism instead
// of exhausting a column run in one bank group. This is a bijective mapping.
namespace Ramulator {
// Bank-interleaved mapper for non-HBM hierarchies. All level bits are retained.
class IOReadBankInterleave : public IAddrMapper, public AddrMapperBase {
 RAMULATOR_REGISTER_IMPLEMENTATION_DERIVED(IAddrMapper,IOReadBankInterleave,AddrMapperBase,"IOReadBankInterleave")
 void init() override {AddrMapperBase::init();}
 void apply(Request& req) override {
  req.addr_vec.resize(m_num_mapped_levels+1,-1);
  Addr_t addr=req.intra_channel_addr>>m_tx_offset;
  for(int i=0;i<m_num_mapped_levels;i++)
   if(i!=m_col_idx && i!=m_row_idx)req.addr_vec[i+1]=slice_lower_bits(addr,m_addr_bits[i]);
  req.addr_vec[m_col_idx+1]=slice_lower_bits(addr,m_addr_bits[m_col_idx]);
  req.addr_vec[m_row_idx+1]=slice_lower_bits(addr,m_addr_bits[m_row_idx]);
  if(addr!=0)throw std::runtime_error("memory address exceeds configured capacity");
 }
};
class IOReadPCInterleave : public IAddrMapper, public AddrMapperBase {
 RAMULATOR_REGISTER_IMPLEMENTATION_DERIVED(IAddrMapper,IOReadPCInterleave,AddrMapperBase,"IOReadPCInterleave")
 bool m_column_before_sid=false;
 void init() override {RAMULATOR_PARSE_PARAM(m_column_before_sid,bool,"column_before_sid").default_val(false);AddrMapperBase::init();if(m_num_mapped_levels!=6 || m_addr_bits[0]!=1)throw std::runtime_error("expected HBM3 hierarchy");}
 void apply(Request& req) override {
  req.addr_vec.resize(m_num_mapped_levels+1,-1);
  Addr_t addr=req.intra_channel_addr>>m_tx_offset;
  req.addr_vec[1]=slice_lower_bits(addr,m_addr_bits[0]);
  // Keep bank-group/bank interleaving; batching columns within a SID avoids
  // needless die-selection turnarounds. Both orders are bijective and preserve
  // channel / pseudochannel striping. Old configs retain their original order.
  const std::array<int,5> order=m_column_before_sid ? std::array<int,5>{2,3,5,1,4} : std::array<int,5>{2,3,1,5,4};
  for(int i : order)req.addr_vec[i+1]=slice_lower_bits(addr,m_addr_bits[i]);
  if(addr!=0)throw std::runtime_error("HBM stack address exceeds configured capacity");
 }
};
}

namespace {
constexpr unsigned lanes=32, max_pending_per_lane=256;
struct Region { uint64_t base,size;unsigned scalar_bits;bool metadata,synthetic;std::string path; };
struct Stack {
  std::unordered_map<uint32_t,Region> regions;
  bool layout_loaded=false;
  std::ofstream trace;
  uint64_t logical_reads=0, logical_bytes=0;
  std::unique_ptr<Ramulator::IFrontEnd> fe;
  std::unique_ptr<Ramulator::IMemorySystem> mem;
  std::array<std::deque<uint32_t>,lanes> completed;
  std::array<unsigned,lanes> reserved{};
  std::array<bool,lanes> issued_this_cycle{}, popped_this_cycle{};
  std::unordered_set<uint64_t> live;
  struct Waiter {unsigned lane;uint32_t tag;uint64_t key;};
  struct Transaction {uint64_t address;uint32_t tag;std::vector<Waiter> waiters;};
  // Only wider native bursts need assembly. Key by BOTH tile tag and address:
  // distinct tile reads never become a cache hit. No unbounded request queue.
  std::unordered_map<uint64_t,std::unordered_map<uint32_t,std::shared_ptr<Transaction>>> joined;
  unsigned tx_bytes=32;
  uint64_t physical_transactions=0, physical_bytes=0, joined_bursts=0;
  uint32_t chiplet;
  uint64_t fabric_fs, tick_fs, residue_fs=0, cycles=0, ticks=0, submitted=0, returned=0, refused=0, highwater=0;
  Stack(uint32_t chip,uint64_t period):chiplet(chip),fabric_fs(period) {
    const char* path=std::getenv("ELASTICY_RAMULATOR_CONFIG");
    if (!path || !period) throw std::runtime_error("ELASTICY_RAMULATOR_CONFIG and positive fabric period required");
    auto cfg=Ramulator::Config::parse_config_file(path);
    fe.reset(Ramulator::Factory::create_frontend(cfg));
    mem.reset(Ramulator::Factory::create_memory_system(cfg));
    fe->connect_memory_system(mem.get()); mem->connect_frontend(fe.get());
    tx_bytes=mem->get_tx_bytes();
    if(tx_bytes!=32 && tx_bytes!=64)throw std::runtime_error("IO adapter supports 32- or 64-byte native transactions");
    // In pinned 2.1 get_tCK() is the controller tick period, including
    // HBM3 tick_multiplier=2. Do NOT divide it a second time.
    tick_fs=std::llround(double(mem->get_tCK())*1000000.0);
    if(!tick_fs) throw std::runtime_error("invalid memory tick period");
    if(const char* dir=std::getenv("RAMIO_TRACE_DIR")) {
      trace.open(std::string(dir)+"/chiplet-"+std::to_string(chip)+".csv");
      if(!trace)throw std::runtime_error("cannot open per-chiplet trace");
      trace<<"event,chiplet,fabric_cycle,lane,address,tag,bytes\n";
    }
  }
  ~Stack() {
    std::printf("RAMIO_PHYSICAL transactions=%llu bytes=%llu native_bytes=%u joined_bursts=%llu\n",
      (unsigned long long)physical_transactions,(unsigned long long)physical_bytes,tx_bytes,(unsigned long long)joined_bursts);
    mem->finalize(); fe->finalize();
  }
};
std::unordered_map<uint32_t,std::unique_ptr<Stack>> stacks;
std::unordered_set<uint32_t> owners;
uint32_t next_handle=1;
Stack& at(uint32_t h) { auto it=stacks.find(h); if(it==stacks.end()) throw std::runtime_error("invalid Ramulator handle"); return *it->second; }
[[noreturn]] void die(const char* fn,const std::exception& e){std::fprintf(stderr,"RAMIO_FATAL %s: %s\n",fn,e.what());std::abort();}
}
extern "C" uint32_t ramio_create(uint32_t chiplet,uint64_t period) {
 try {
  if(owners.count(chiplet)) throw std::runtime_error("duplicate memory-system owner for physical chiplet");
  auto s=std::make_unique<Stack>(chiplet,period); const auto h=next_handle++;
  stacks.emplace(h,std::move(s)); owners.insert(chiplet); return h;
 } catch(const std::exception& e){die(__func__,e);}
}
extern "C" uint8_t ramio_send(uint32_t h,uint32_t lane,uint64_t addr,uint32_t tag,uint8_t valid) {
 if(!valid)return 0;
 try {
  auto& s=at(h);
  if(lane>=lanes || (addr&31) || ((addr>>5)&31)!=lane) throw std::runtime_error("invalid burst alignment or lane");
  if(s.issued_this_cycle[lane] || s.reserved[lane]>=max_pending_per_lane){s.refused++;return 0;}
  uint64_t key=(uint64_t(lane)<<32)|tag;
  if(s.live.count(key)) throw std::runtime_error("duplicate in-flight burst tag");
  auto complete=[&s](const Stack::Waiter& w){
    if(!s.live.erase(w.key))throw std::runtime_error("duplicate completion");
    if(s.completed[w.lane].size()>=max_pending_per_lane)throw std::runtime_error("completion reservation overflow");
    s.completed[w.lane].push_back(w.tag);
  };
  auto base=addr & ~uint64_t(s.tx_bytes-1);
  std::shared_ptr<Stack::Transaction> tx;
  if(s.tx_bytes>32){
    auto i=s.joined.find(base);
    if(i!=s.joined.end()){auto j=i->second.find(tag);if(j!=i->second.end())tx=j->second;}
  }
  if(tx){
    if(tx->waiters.size()>=s.tx_bytes/32)throw std::runtime_error("native burst overfull");
    tx->waiters.push_back({lane,tag,key});s.joined_bursts++;
  }else{
    tx=std::make_shared<Stack::Transaction>(Stack::Transaction{base,tag,{{lane,tag,key}}});
    Ramulator::Request req(base,Ramulator::Request::Type::Read,-1,[&s,tx,complete](Ramulator::Request&){
      for(const auto& w:tx->waiters)complete(w);
      if(s.tx_bytes>32){auto& entries=s.joined.at(tx->address);entries.erase(tx->tag);if(entries.empty())s.joined.erase(tx->address);}
    });
    req.size_bytes=s.tx_bytes;
    if(!s.mem->send(req)){s.refused++;return 0;}
    if(s.tx_bytes>32)s.joined[base].emplace(tag,tx);
    s.physical_transactions++;s.physical_bytes+=s.tx_bytes;
    if(s.trace)s.trace<<"native,"<<s.chiplet<<','<<s.cycles<<','<<lane<<','<<base<<','<<tag<<','<<s.tx_bytes<<"\n";
  }
  s.live.insert(key);s.reserved[lane]++;s.issued_this_cycle[lane]=true;s.submitted++;
  s.highwater=std::max(s.highwater,s.submitted-s.returned);
  if(s.trace)s.trace<<"burst,"<<s.chiplet<<','<<s.cycles<<','<<lane<<','<<addr<<','<<tag<<",32\n";
  return 1;
 } catch(const std::exception& e){die(__func__,e);}
}
extern "C" void ramio_tick(uint32_t h) {
 try {auto& s=at(h);s.residue_fs+=s.fabric_fs;
  while(s.residue_fs>=s.tick_fs){s.mem->tick();s.ticks++;s.residue_fs-=s.tick_fs;}
  s.cycles++;s.issued_this_cycle.fill(false);s.popped_this_cycle.fill(false);
 } catch(const std::exception& e){die(__func__,e);}
}
extern "C" uint64_t ramio_pop(uint32_t h,uint32_t lane) {
 try {auto& s=at(h);if(lane>=lanes)throw std::runtime_error("invalid return lane");
  if(s.popped_this_cycle[lane] || s.completed[lane].empty())return 0;
  auto tag=s.completed[lane].front();s.completed[lane].pop_front();s.reserved[lane]--;s.returned++;s.popped_this_cycle[lane]=true;
  return (uint64_t(1)<<32)|tag;
 } catch(const std::exception& e){die(__func__,e);}
}
extern "C" uint64_t ramio_stat(uint32_t h,uint32_t field) {
 try {auto& s=at(h);switch(field){case 0:return s.cycles;case 1:return s.ticks;case 2:return s.submitted;case 3:return s.returned;case 4:return s.refused;case 5:return s.highwater;case 6:return s.tick_fs;case 7:return s.logical_reads;case 8:return s.logical_bytes;case 9:return s.chiplet;case 10:return s.physical_transactions;case 11:return s.physical_bytes;case 12:return s.tx_bytes;default:throw std::runtime_error("invalid stat");}}
 catch(const std::exception& e){die(__func__,e);}
}
extern "C" void ramio_destroy(uint32_t h) {
 try {auto& s=at(h);if(s.submitted!=s.returned)throw std::runtime_error("destroy with undrained requests");owners.erase(s.chiplet);stacks.erase(h);}
 catch(const std::exception& e){die(__func__,e);}
}

namespace {
Region& region(Stack& s,uint32_t file) {
 if(!s.layout_loaded){
  const char* path=std::getenv("ELASTICY_IO_LAYOUT");if(!path)throw std::runtime_error("ELASTICY_IO_LAYOUT required for tensor reads");
  auto config=Ramulator::Config::parse_config_file(path);
  auto region_list=config["regions"];
  for(const auto& v:region_list.seq()){
   if(v["chiplet"].as<unsigned>()!=s.chiplet)continue;
   Region r{v["base"].as<uint64_t>(),v["size"].as<uint64_t>(),v["simulation_scalar_bits"].as<unsigned>(),v["metadata"].as<bool>(),v["synthetic"].as<bool>(),v["path"].as<std::string>()};
   if(!r.size || (r.base&31) || (r.size&31) || r.base> (uint64_t(16)<<30) || r.size>(uint64_t(16)<<30)-r.base || !r.scalar_bits || 16%r.scalar_bits)throw std::runtime_error("invalid tensor memory region");
   for(const auto& [id,old]:s.regions)if(r.base<old.base+old.size && old.base<r.base+r.size)throw std::runtime_error("overlapping tensor regions");
   if(r.metadata && r.synthetic)throw std::runtime_error("control metadata cannot use synthetic data");
   if(!s.regions.emplace(v["file_id"].as<unsigned>(),r).second)throw std::runtime_error("duplicate file allocation");
  }
  s.layout_loaded=true;
 }
 auto it=s.regions.find(file);if(it==s.regions.end())throw std::runtime_error("tensor file has no physical allocation on this chiplet");return it->second;
}
}
extern "C" uint64_t ramio_address(uint32_t h,uint32_t file,uint64_t addr,uint32_t bits,uint8_t metadata){
 try{auto& s=at(h);auto&r=region(s,file);if(bool(metadata)!=r.metadata)throw std::runtime_error("metadata/layout mismatch");
  uint64_t scale=r.metadata?1:16/r.scalar_bits;
  if(!bits || (!r.metadata && bits%r.scalar_bits))throw std::runtime_error("nonintegral BF16 read");
  uint64_t bytes=r.metadata?(uint64_t(bits)+7)/8:uint64_t(bits)/r.scalar_bits*2;
  if(!bytes || bytes>512 || addr>r.size/scale || bytes>r.size-addr*scale)throw std::runtime_error("tensor read out of physical allocation");
  s.logical_reads++;s.logical_bytes+=bytes;
  if(s.trace)s.trace<<"logical,"<<s.chiplet<<','<<s.cycles<<",-1,"<<r.base+addr*scale<<','<<file<<','<<bytes<<'\n';
  return r.base+addr*scale;
 }catch(const std::exception&e){die(__func__,e);}
}
// BDPI wide return. Payload width is compile-time checked by the build driver.
#ifndef RAMIO_PAYLOAD_BITS
#define RAMIO_PAYLOAD_BITS 256
#endif
extern "C" void ramio_payload(uint32_t* out,uint32_t h,uint32_t file,uint64_t addr,uint32_t bits){
 try{auto&r=region(at(h),file);std::memset(out,0,(RAMIO_PAYLOAD_BITS+31)/32*4);
  if(bits>RAMIO_PAYLOAD_BITS)throw std::runtime_error("payload exceeds model width");
  if(r.synthetic)return;
  uint64_t bytes=(uint64_t(bits)+7)/8;if(!bytes || addr%bytes)throw std::runtime_error("unaligned functional image read");
  std::ifstream f(r.path,std::ios::binary);if(!f)throw std::runtime_error("cannot open functional read image");
  uint64_t digits=(bits+3)/4;f.seekg((addr/bytes)*(digits+1));std::string line(digits,'0');f.read(line.data(),digits);
  if(uint64_t(f.gcount())!=digits)throw std::runtime_error("short functional image read");
  for(uint64_t j=0;j<digits;j++){char c=line[digits-1-j];unsigned d=c>='0'&&c<='9'?c-'0':c>='a'&&c<='f'?c-'a'+10:c>='A'&&c<='F'?c-'A'+10:99;if(d==99)throw std::runtime_error("invalid hex payload");out[j/8]|=d<<((j%8)*4);}
 }catch(const std::exception&e){die(__func__,e);}
}
