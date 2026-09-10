// Differential test against the exact operator in the retained node.so.
#include "bs_wide_data.h"
#include <dlfcn.h>
#include <cassert>
#include <cstdint>
#include <cstring>
#include <cstdio>
#include <vector>

// Function-call ABI test uses real WideData objects; private fields stay intact.
using Assign = WideData& (*)(WideData*, const WideData&);
int main(int argc, char** argv) {
    assert(argc == 3);
    void* old_lib = dlopen(argv[1], RTLD_NOW | RTLD_LOCAL);
    void* new_lib = dlopen(argv[2], RTLD_NOW | RTLD_LOCAL);
    assert(old_lib && new_lib);
    auto old_assign = (Assign)dlsym(old_lib, "_ZN8WideDataaSERKS_");
    auto new_assign = (Assign)dlsym(new_lib, "_ZN8WideDataaSERKS_");
    assert(old_assign && new_assign && old_assign != new_assign);
    unsigned cases=0;
    for (unsigned bits : {0u, 1u, 31u, 32u, 33u, 64u, 65u, 128u, 1024u, 1086u, 1438u, 8192u}) {
        WideData source(bits, false), original(bits, false), candidate(bits, false);
        for (unsigned i=0; i<source.numWords(); ++i) source.data[i]=0x9e3779b9u*(i+1);
        old_assign(&original, source); new_assign(&candidate, source);
        assert(original.size()==candidate.size());
        assert(!original.numWords() || !memcmp(original.data,candidate.data,original.numWords()*4));
        new_assign(&candidate,candidate);
        assert(!original.numWords() || !memcmp(original.data,candidate.data,original.numWords()*4));
        ++cases;
        if (source.numWords()>1) {
            // Temporarily supply aliased buffers; restore owned pointers before destruction.
            for (int shift : {-1,1}) {
                std::vector<unsigned> a(source.numWords()+2), b(a.size());
                for (unsigned i=0;i<a.size();++i) a[i]=b[i]=i*17+3;
                unsigned *sp=source.data,*op=original.data,*cp=candidate.data;
                source.data=a.data()+(shift<0); original.data=a.data()+(shift>0);
                old_assign(&original,source);
                source.data=b.data()+(shift<0); candidate.data=b.data()+(shift>0);
                new_assign(&candidate,source);
                assert(a==b);
                source.data=sp; original.data=op; candidate.data=cp;
                ++cases;
            }
        }
    }
    printf("PASS %u differential cases including self-assignment and overlap\n",cases);
}
