// src/SMU/c_mem.c
#include <stdint.h>
#include <stdlib.h>
#include <string.h>
#include "bsvdpi_min.h" // defines bsvBitVecVal; use 32-bit here

typedef bsvBitVecVal word_t; // BDPI chunk (32-bit if shim uses unsigned int)

typedef struct
{
    word_t *words;            // flat array of entries
    uint32_t words_per_entry; // in units of word_t
    uint32_t n_entries;       // number of addresses
} mem_t;

static mem_t *g_mems = NULL;
static uint32_t g_cap = 0;
static uint32_t g_cnt = 0;

static uint32_t new_slot(void)
{
    if (g_cnt == g_cap)
    {
        uint32_t newcap = g_cap ? g_cap * 2 : 8;
        mem_t *nm = (mem_t *)calloc(newcap, sizeof(mem_t));
        if (g_mems)
        {
            memcpy(nm, g_mems, g_cap * sizeof(mem_t));
            free(g_mems);
        }
        g_mems = nm;
        g_cap = newcap;
    }
    return g_cnt++;
}

// BDPI prototypes (must match BSV):
//   import "BDPI" function Bit#(32)  c_mem_new (Bit#(32) n_entries, Bit#(32) entry_bits);
//   import "BDPI" function Action    c_mem_write(Bit#(32) hid, Bit#(32) addr, EntryBits data);
//   import "BDPI" function EntryBits c_mem_read (Bit#(32) hid, Bit#(32) addr);
// For a returned bitvector, C signature is: void c_mem_read(bsvBitVecVal* result, ...);

unsigned int c_mem_new(unsigned int n_entries, unsigned int entry_bits)
{
    uint32_t hid = new_slot();
    mem_t *m = &g_mems[hid];

    m->n_entries = n_entries;

    uint32_t word_bits = 8u * (uint32_t)sizeof(word_t);
    m->words_per_entry = (entry_bits + word_bits - 1) / word_bits; // ceil-div

    size_t total_words = (size_t)m->n_entries * (size_t)m->words_per_entry;
    m->words = (word_t *)calloc(total_words, sizeof(word_t));
    return hid;
}

void c_mem_write(unsigned int hid, unsigned int addr, const bsvBitVecVal *data)
{
    if (hid >= g_cnt)
        return;
    mem_t *m = &g_mems[hid];
    if (!m->words || addr >= m->n_entries)
        return;

    word_t *dst = m->words + ((size_t)addr * m->words_per_entry);
    memcpy(dst, data, (size_t)m->words_per_entry * sizeof(word_t));
}

// RESULT POINTER FIRST for BDPI-returned bitvectors
void c_mem_read(bsvBitVecVal *result, unsigned int hid, unsigned int addr)
{
    if (hid >= g_cnt)
        return;
    mem_t *m = &g_mems[hid];

    if (!m->words || addr >= m->n_entries)
    {
        if (m && result)
            memset(result, 0, (size_t)m->words_per_entry * sizeof(word_t));
        return;
    }

    word_t *src = m->words + ((size_t)addr * m->words_per_entry);
    memcpy(result, src, (size_t)m->words_per_entry * sizeof(word_t));
}
