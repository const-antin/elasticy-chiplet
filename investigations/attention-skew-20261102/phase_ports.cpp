#include <fstream>
#include <iostream>
#include <string>
#include <map>
#include <tuple>
#include <climits>
#include <cstdlib>
using namespace std;
struct S {long long first=LLONG_MAX,last=-1,end=-1,n=0;};
int main(int argc,char**argv){map<tuple<int,int,int,string,int>,S> stats;map<int,S> reads;string l;
for(int i=1;i<argc;i++){ifstream f(argv[i]);while(getline(f,l)){
if(l.find("[AR_TRACE ")!=string::npos){
 long long cc,addr;int fid,bits;
 if(sscanf(l.c_str(),"[AR_TRACE CC:%lld file_path_id:%d address:%lld bits:%d]",&cc,&fid,&addr,&bits)==4){auto &v=reads[fid];v.first=min(v.first,cc);v.last=max(v.last,cc);v.n++;}
 continue;
}
if(l.find("VC Interconnect ->")==string::npos)continue;
auto c=l.find("[CC:"),p=l.find("[Port "),t=l.find(" to ("),s=l.find("StreamID { id:"),ct=l.find("compute_type: ComputeType_");
if(c==string::npos||p==string::npos||t==string::npos||s==string::npos||ct==string::npos)continue;
long long cc=strtoll(l.c_str()+c+4,nullptr,10);int port=atoi(l.c_str()+p+6),sid=atoi(l.c_str()+s+14),x,y;
if(sscanf(l.c_str()+t," to (%d, %d):",&x,&y)!=2)continue;
ct+=26;auto e=l.find_first_of(" ,}",ct);string typ=l.substr(ct,e-ct);auto &v=stats[{x,y,sid,typ,port}];
if(l.find("tagged Tag_Data <tagged Tag_Tile")!=string::npos){v.first=min(v.first,cc);v.last=max(v.last,cc);v.n++;}
else if(l.find("tagged Tag_EndToken")!=string::npos)v.end=max(v.end,cc);
}}
if(const char* path=getenv("SKEW_KV_OUTPUT")){ofstream o(path);o<<"file_path_id,first,last,tiles\n";for(auto &[fid,v]:reads)o<<fid<<','<<v.first<<','<<v.last<<','<<v.n<<'\n';}
cout<<"x,y,sid,type,port,first,last,end,tiles\n";
for(auto&[k,v]:stats){auto[x,y,sid,typ,p]=k;cout<<x<<','<<y<<','<<sid<<','<<typ<<','<<p<<','<<(v.n?v.first:-1)<<','<<v.last<<','<<v.end<<','<<v.n<<'\n';}}
