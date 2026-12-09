#define SND_RATE	48000 //Hz
#define SND_VOL		24

F64 kvm_spk_phase;
U64 kvm_hpet0;
I64 kvm_dc_body,kvm_hpet_freq,kvm_ns0,kvm_vga_idx;

Bool KvmDevicesInit(U64 task)
{//The RAM capture has no HPET counter. Resume the last screen refresh's epoch.
  U64 drv;
  I64 drvs,off;
  F64 refresh;
  if (!GuestNamesFind(task) || (kvm_dc_body=GuestMember("CDC","body"))<0) return FALSE;
  GuestMembersGet("CBlkDevGlbls","let_to_drv\0",&drvs,"blkdev",FALSE);
  off=GuestMember("CDrv","dv_signature");
  if (!guest.ms_irq || !drvs || off<0 || !guest.gr_dc1 || !guest.gr_zoomed_dc || !guest.gr_zoom ||
	!guest.hpet_initial || !(kvm_hpet_freq=GuestU64(guest.hpet_freq))) return FALSE;
  mem[guest.ms_hard_installed]=mem[guest.ms_irq]=TRUE;
  if (drv=GuestU64(drvs+('T'-'A')*8))
    MemSet(mem+drv+off,0,4); //The capture's CD drive has no device here.
  MemCpy(&refresh,mem+guest.winmgr_last_refresh_tS,8);
  kvm_hpet0=GuestU64(guest.hpet_initial)+kvm_hpet_freq*refresh;
  kvm_ns0=KbdNow();
  KbdRst();KbdRptSet(TRUE);
  VgaPaletteInit();
  return TRUE;
}

U64 KvmMmioRead(U64 addr)
{
  I64 ns;
  U64 ticks;
  if (addr!=0xFED000F0 && addr!=0xFED000F4) return 0;
  ns=KbdNow()-kvm_ns0;
  ticks=kvm_hpet0+ns/NS_SEC*kvm_hpet_freq+ns%NS_SEC*kvm_hpet_freq/NS_SEC;
  if (addr==0xFED000F4) return ticks>>32;
  return ticks;
}

Bool KvmVideo(U64 *dst)
{//TempleOS has finished its planar buffer when it selects VGA plane zero.
  U64 body,dc=GuestU64(guest.gr_dc1);
  if (GuestU64(guest.gr_zoom)!=1) dc=GuestU64(guest.gr_zoomed_dc);
  body=GuestU64(dc+kvm_dc_body);
  if (!body || body>mem_size || mem_size-body<153600) return FALSE;
  return VideoPlanes(mem+body,dst,TRUE);
}

U64 KvmPortIn(I64 port,I64 size)
{
  if (port==0x1F0 && ata_wr) return 0;
  return IsaIn(port,size);
}

U0 KvmPortOut(I64 port,U64 v,I64 size)
{
  I64 b=v&255;
  switch (port) {
    case 0x92: if (v&1) KvmReset(); break;
    case 0xE9: KvmDebug(v); break;
    case 0x3C4: kvm_vga_idx=b; break;
    case 0x3C5: if (kvm_vga_idx==2 && b==1) KvmPresent(); break;
    default: IsaOut(port,v,size);
  }
}

U0 KvmSpeaker(U8 *dst,I64 count,I64 divisor,Bool on)
{//Continue the PIT channel 2 square wave across host audio buffers.
  F64 step;
  if (!on || !divisor) {
    MemSet(dst,128,count);
    return;
  }
  step=1193182.0/divisor/SND_RATE;
  while (count--) {
    kvm_spk_phase+=step;
    kvm_spk_phase-=Floor(kvm_spk_phase);
    if (kvm_spk_phase<0.5) *dst++=128+SND_VOL;
    else *dst++=128-SND_VOL;
  }
}
