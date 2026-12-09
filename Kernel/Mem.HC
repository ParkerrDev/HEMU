#define MMIO_HPET	0xFED00000
#define MMIO_LAPIC	0xFEE00000

U64 MmioRd(U32 addr)
{//Uncached aliases use the same low 32-bit device register addresses.
  if (addr==MMIO_LAPIC+0x20) return MyCore<<24;
  if (addr==MMIO_LAPIC+0x30) return 0x50014;
  if (addr==MMIO_HPET+0xF0) return hpet_ctr;
  if (addr==MMIO_HPET+0xF4 || addr==MMIO_HPET+0xF8) return hpet_ctr>>32;
  return 0;
}

U0 MmioWr(U32 addr,U64 v)
{//The atomic interrupt request publishes prior writes to the receiving core.
  I64 dest;
  if (addr==MMIO_LAPIC+0x310)
    g_icr_high[MyCore]=v;
  else if (addr==MMIO_LAPIC+0x300 && !(v>>8&7)) {
    dest=g_icr_high[MyCore]>>24;
    if (0<=dest<g_ncore && dest!=MyCore)
      __a_xchg64(&g_ipi_pending[dest],v&0xFF|0x100);
  }
}

U64 RdMem(U64 a,I64 sz)
{//TempleOS aliases RAM at 2^40; devices outside it retain MMIO routing.
  if (a>=mem_size) {
    a&=0xFFFFFFFFFF;
    if (a>=mem_size)
      return MmioRd(a);
  }
  if (sz==8)
    return *(mem+a)(U64*);
  if (sz==4)
    return *(mem+a)(U32*);
  if (sz==2)
    return *(mem+a)(U16*);
  return mem[a];
}

U0 WrMem(U64 a,I64 sz,U64 v)
{//Unaligned little-endian RAM accesses match x86 and WASM loads/stores.
  if (a>=mem_size) {
    a&=0xFFFFFFFFFF;
    if (a>=mem_size) {
      MmioWr(a,v);
      return;
    }
  }
  if (sz==8)
    *(mem+a)(U64*)=v;
  else if (sz==4)
    *(mem+a)(U32*)=v;
  else if (sz==2)
    *(mem+a)(U16*)=v;
  else
    mem[a]=v;
}
