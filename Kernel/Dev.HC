#define WIN_SURFACE_PORT 0x5047
#define WIN_SURFACE_LIMIT 32000000
Bool g_win_surface=FALSE,g_win_run=FALSE;
I64 g_win_start=0;

Bool WinSurfaceActive()
{//A failed transaction retains its capture barrier until machine restart.
  return g_win_surface;
}

U8 *ata_buf;

U8 *AtaBuffer(I64 lba,I64 cnt,Bool write)
{
  if (!write) __host_disk(lba,cnt,ata_buf);
  return ata_buf;
}

#include "Ata"
class CPic
{
  I64 base,mask,irr,isr,init_step;
} pic[2];
I64 irq_count;
extern U0 KbdTick();
#include "Time"
#define KbdNow TscRead

U0 KbdIrq(I64 irq)
{
  pic[irq>>3].irr|=1<<(irq&7);
}

#include "Kbd"

#include "Rtc"
#include "Vga"
#include "Isa"

I64 spk_ctrl;

U0 UpdateSpk()
{//PIT channel 2 drives the speaker while both port 0x61 gates are set.
  if (spk_ctrl==3 && pit[2].divisor)
    __host_snd(1193182.0/pit[2].divisor,TscRead);
  else
    __host_snd(0.0,TscRead);
}

U0 DevInit()
{//The ATA PIO staging buffer belongs to the device, not guest RAM.
  ata_buf=MAlloc(256*512);
}

U0 DevRst()
{//A machine reset abandons incomplete transfers and pending replies.
  TimeRst;
  KbdRst;
  AtaRst;
  MemSet(pic,0,sizeof(pic));
  pic[0].mask=pic[1].mask=0xFF;
  irq_count=rtc_idx=rtc_time=0;
  spk_ctrl=0;
  MemSet(vga_dac,0,sizeof(vga_dac));
  VgaPaletteInit;
  UpdateSpk;
}

Bool PicPending()
{
  return pic[0].irr&~pic[0].mask || pic[1].irr&~pic[1].mask;
}

I64 PicNext()
{//Claim one vector; the CPU owns delivery through its IDT.
  CPic *chip;
  I64 irq,pending;
  for (chip=pic;chip<pic+2;chip++) {
    pending=chip->irr&~chip->mask&0xFF;
    irq=Bsf(pending);
    if (pending && (irq!=2 || chip!=pic)) { //The slave owns IRQ2.
      chip->irr&=~(1<<irq);
      chip->isr|=1<<irq;
      irq_count++;
      return chip->base+irq;
    }
  }
  return -1;
}

U64 IoInWidth(U64 port,I64 width)
{
  if (port==WIN_SURFACE_PORT) {
    if (MyCore || rfl&0x200 || halted || !g_win_run || g_win_surface)
      return 0;
    if (!__capture_lock)
      return 0;
    g_win_start=icount;
    g_win_surface=TRUE;
    return 1;
  }
  if (port==0x21 || port==0xA1) return pic[port>>7].mask;
  if (port==0x40) return PitRead;
  if (port==0x61) return spk_ctrl;
  if (port>=0x170 && port<=0x177) port+=0x80;
  if (width!=4) width=2; //The browser ATA interface transfers words or dwords.
  return IsaIn(port,width);
}

U0 IoOutWidth(U64 port,U64 v,I64 width)
{
  CPic *chip;
  I64 b=v&255;
  chip=&pic[port>>7&1];
  switch (port) {
    case WIN_SURFACE_PORT:
      if (!v && !MyCore && !(rfl&0x200) && !halted && g_win_surface) {
	__capture_unlock;
	g_win_surface=FALSE;
      }
      break;
    case 0x43: PitCmd(b); break;
    case 0x40: case 0x42:
      if (PitWrite(port-0x40,b) && port==0x42) UpdateSpk;
      break;
    case 0x61:
      spk_ctrl=b&3;
      UpdateSpk;
      break;
    case 0x20: case 0xA0:
      if (b&0x10) chip->init_step=1;
      else if (b==0x20) chip->isr&=chip->isr-1;
      break;
    case 0x21: case 0xA1:
      if (chip->init_step) {
	if (chip->init_step==1) chip->base=b;
	chip->init_step=(chip->init_step+1)&3;
      } else chip->mask=b;
      break;
    default:
      if (port>=0x170 && port<=0x177) port+=0x80;
      if (width!=4) width=2;
      IsaOut(port,v,width);
  }
}

U64 IoIn(U64 port)
{
  return IoInWidth(port,2);
}

U0 IoOut(U64 port,U64 v)
{
  IoOutWidth(port,v,2);
}
