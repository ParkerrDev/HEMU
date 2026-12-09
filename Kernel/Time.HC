//A frame distributes elapsed nanoseconds over its instructions. The HPET
//uses the captured frequency; the PIT counts at the crystal frequency.

#define NS_SEC		1000000000
#define PIT_FREQ	1193182 //The PIT's crystal, in Hz.

U64 tsc,hpet_ctr;
class CPit
{
  U16 reload;
  Bool high_next;
  I64 divisor;
} pit[3];

I64 hpet_freq,hpet_frac,pit_counter,pit_frac,pit_latch=-1;
Bool pit_rlo;
I64 time_frame_ns,time_frame_i, //The frame's time, over its instructions.
      time_i,time_ns,	//How many of those ran, and the time they got.
      time_idle;	//How many of them the CPU spent in HLT.

U64 TscRead()
{//All cores read one clock. Reading it does not change time.
  return tsc;
}

U0 TimeFrame(I64 ns,I64 n)
{//A frame of ns nanoseconds and n instructions starts.
  time_frame_ns=ns;
  time_frame_i=n;
  time_i=time_ns=time_idle=0;
}

U0 TimeRst()
{//Reset devices before loading a machine's saved clocks and registers.
  tsc=hpet_ctr=hpet_frac=0;
  hpet_freq=100000000;
  MemSet(pit,0,sizeof(pit));
  pit_counter=pit_frac=0;
  pit_latch=-1;
  pit_rlo=TRUE;
  TimeFrame(0,0);
}

U0 TimeAdd(I64 ns)
{//ns nanoseconds pass for the TSC, the HPET and the PIT.
  I64 n;
  tsc+=ns;
  KbdTick;
  hpet_frac+=ns*hpet_freq;
  hpet_ctr+=hpet_frac/NS_SEC;
  hpet_frac%=NS_SEC;
  if (pit[0].divisor) {
    pit_frac+=ns*PIT_FREQ;
    n=pit_frac/NS_SEC;
    pit_frac-=n*NS_SEC;
    pit_counter-=n;
    if (pit_counter<=0) {
      pit_counter=pit_counter%pit[0].divisor+pit[0].divisor;
      pic[0].irr|=1;
    }
  }
}

U0 TimeRun(I64 n)
{//n more of the frame's instructions ran: they get their share of its
//time. Past the frame's count, the frame's time is all used.
  I64 ns=time_frame_ns;
  time_i+=n;
  if (time_frame_i>0 && time_i<time_frame_i)
    ns=time_frame_ns*time_i/time_frame_i;
  if (ns>time_ns) {
    TimeAdd(ns-time_ns);
    time_ns=ns;
  }
}

I64 TimeTickWait()
{//Instructions until the PIT raises IRQ0, at least one. The rest of the
//frame if IRQ0 comes later, I64_MAX if no more time passes in it.
  I64 ns;
  if (!pit[0].divisor || !time_frame_ns || time_i>=time_frame_i)
    return I64_MAX;
  ns=time_ns+(pit_counter*NS_SEC-pit_frac+PIT_FREQ-1)/PIT_FREQ;
  if (ns>=time_frame_ns)
    return time_frame_i-time_i;
  return MaxI64((ns*time_frame_i+time_frame_ns-1)/time_frame_ns-time_i,1);
}

U0 PitCmd(I64 v)
{//The select command starts a two-byte reload or latches the timer count.
  I64 ch=v>>6;
  if (ch==2 || !ch && v&0x30)
    pit[ch].high_next=FALSE;
  else if (!ch) {
    pit_latch=pit_counter;
    pit_rlo=TRUE;
  }
}

Bool PitWrite(I64 ch,U8 b)
{//Commit the reload only when its high byte arrives.
  CPit *p=&pit[ch];
  if (p->high_next) {
    p->reload|=b<<8;
    p->divisor=p->reload;
    if (!ch) {
      if (!p->divisor) p->divisor=65536;
      pit_counter=p->divisor;
    }
  } else
    p->reload=b;
  p->high_next=!p->high_next;
  return !p->high_next;
}

U64 PitRead()
{//IN 0x40: the latched count, else the count, low byte first.
  I64 count=pit_counter;
  if (pit_latch>=0) count=pit_latch;
  pit_rlo=!pit_rlo;
  if (pit_rlo) pit_latch=-1; //The high byte consumes the latch.
  return count.u8[pit_rlo];
}
