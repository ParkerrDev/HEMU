#include "Host" //Every import HEMU makes.
#include "Core" //Per-core CPU state.

U8 *mem; //Guest RAM. An address at or past mem_size is MMIO.
U64 mem_size;
U8 g_pfx[256]; //Legacy prefix bytes.
#include "Sym" //HEMU finds what it needs in the guest by name.

U8 *g_desk; //The last complete frame, with the guest's own cursor.
I64 g_desk_ready,g_desk_seq,g_present_seq;
U64 g_capture_rip,g_capture_text;
U64 g_jit_on; //A JIT host sets it after wiring __jit_*.
#include "JitSlot"
CJitSlot g_jit_slots[JIT_SLOTS_NUM];
U8 g_capture_gate[65536];
U64 g_badop;
U64 cr0,cr3,cr4,g_cs,g_ss,idtr_base,idtr_limit,gdtr_base,gdtr_limit;
U64 msr_efer,msr_apic;
#include "Dev"

#include "X86Decode"

U0 InitMem(U64 sz)
{//Boundary-spanning reads use padding beyond the guest's RAM limit.
  mem=MAlloc(sz+16);
  mem_size=sz;
  MemSet(g_pfx,0,sizeof(g_pfx));
  g_pfx[0x66]=1;g_pfx[0x67]=1;g_pfx[0xF0]=1;
  g_pfx[0xF2]=1;g_pfx[0xF3]=1;g_pfx[0x2E]=1;
  g_pfx[0x36]=1;g_pfx[0x3E]=1;g_pfx[0x26]=1;
  g_pfx[0x64]=1;g_pfx[0x65]=1;
  g_desk=MAlloc(640*480);
  DevInit;
}

#include "Mem"

U64 Fetch8()
{
  return mem[rip++];
}

U64 SizeMask(I64 size)
{
  return U64_MAX>>(64-size*8);
}

I64 SignExtTo64(U64 value,I64 size)
{
  I64 shift=64-size*8;
  return (value<<shift)(I64)>>shift;
}

I64 SignOf(U64 value,I64 size)
{//Every bit a copy of the sign: CWD, CDQ and CQO.
  return SignExtTo64(value,size)>>63;
}

I64 FetchImm(I64 size)
{//A sign-extended immediate. A qword operand takes a dword.
  I64 res;
  switch (size) {
    case 1: res=*(mem+rip)(I8 *); break;
    case 2: res=*(mem+rip)(I16 *); break;
    default: size=4;res=*(mem+rip)(I32 *);
  }
  rip+=size;
  return res;
}

U64 FetchU64()
{
  U64 res=*(mem+rip)(U64 *);
  rip+=8;
  return res;
}

U64 RdReg(I64 i,I64 size)
{
  if (size==1 && !rex && 4<=i<8) return reg[i-4].u8[1];
  return reg[i]&SizeMask(size);
}

U0 WrReg(I64 i,I64 size,U64 value)
{//A dword destination clears the upper half of its register.
  if (size>=4) reg[i]=value&SizeMask(size);
  else if (size==2) reg[i].u16[0]=value;
  else if (!rex && 4<=i<8) reg[i-4].u8[1]=value;
  else reg[i].u8[0]=value;
}

#include "Alu"

U64 RdRM(I64 size)
{
  if (isMem) return RdMem(ea,size);
  return RdReg(rm,size);
}

U0 WrRM(I64 size,U64 val)
{
  if (isMem) WrMem(ea,size,val);
  else WrReg(rm,size,val);
}

#include "Atom"
#include "Shift"

U0 StkPush(U64 value,I64 size=8)
{
  reg[4]-=size;
  WrMem(reg[4],size,value);
}

U64 StkPop(I64 size=8)
{
  U64 value=RdMem(reg[4],size);
  reg[4]+=size;
  return value;
}

U0 IntFrame(U64 sp,U64 flags)
{//A long-mode interrupt saves the interrupted stack even at ring zero.
  U64 old_sp=reg[4];
  reg[4]=sp;
  StkPush(g_ss);StkPush(old_sp);StkPush(flags);StkPush(g_cs);StkPush(rip);
}

#include "Except"
#include "MulDiv"

U0 DoStr(I64 op,I64 size)
{//Each element sees the preceding store, including MMIO and forward overlap.
  I64 delta=size;
  U64 count=reg[1],src=reg[6],dst=reg[7],bytes=count*size,value,i;
  U8 *from=mem+src,*to=mem+dst;
  Bool from_si;
  op&=~1;
  if (repf && !g_segbase && !(rfl&F_DF) && count<=mem_size && dst<mem_size &&
	bytes<=mem_size-dst &&
	(op==0xAA || op==0xA4 && src<mem_size && bytes<=mem_size-src)) {
    if (op==0xA4) {
      //SMP and forward overlap must preserve each wide load/store.
      if (size==1 || g_ncore==1 && !(src<dst<src+bytes))
	MemCpy(to,from,bytes);
      else if (size==8)
	for (i=0;i<bytes;i+=8) *(to+i)(U64 *)=*(from+i)(U64 *);
      else if (size==4)
	for (i=0;i<bytes;i+=4) *(to+i)(U32 *)=*(from+i)(U32 *);
      else
	for (i=0;i<bytes;i+=2) *(to+i)(U16 *)=*(from+i)(U16 *);
      reg[6]+=bytes;
    } else {
      value=reg[0];
      switch (size) {
	case 1: MemSet(to,value,count); break;
	case 2: MemSetU16(to,value,count); break;
	case 4: MemSetU32(to,value,count); break;
	case 8: for (i=0;i<bytes;i+=8) *(to+i)(U64 *)=value;
      }
    }
    reg[7]+=bytes;reg[1]=0;
    return;
  }
  if (rfl&F_DF) delta=-size;
  from_si=op==0x6E || op==0xA4 || op==0xA6 || op==0xAC;
  while (!repf || reg[1]) {
    if (from_si) value=RdMem(reg[6],size);
    else if (op==0x6C) value=IoInWidth(reg[2].u16[0],size);
    else value=RdReg(0,size);
    switch (op) {
      case 0x6E: IoOutWidth(reg[2].u16[0],value,size); break; //OUTS.
      case 0xAC: WrReg(0,size,value); break; //LODS.
      case 0xA6: case 0xAE: //CMPS/SCAS.
	dst=RdMem(reg[7],size);
	Arith(7,value,dst,size);
	reg[7]+=delta;
	break;
      default: //INS, MOVS, STOS.
	WrMem(reg[7],size,value);
	reg[7]+=delta;
    }
    if (from_si) reg[6]+=delta;
    if (!repf) break;
    reg[1]--;
    if ((op==0xA6 || op==0xAE) && (repf==1 ^^ rfl&F_ZF!=0)) break;
  }
}

U64 *MsrPtr(U32 index)
{//The MSRs V5.03 writes. Others drop the write.
  if (index==0x1B) return &msr_apic;
  if (index==0xC0000080) return &msr_efer;
  if (index==0xC0000100) return &msr_fsbase;
  if (index==0xC0000101) return &msr_gsbase;
  return NULL;
}

#include "CpuId"

U0 DoInt(I64 vec)
{//An interrupt in long mode saves the full stack frame.
  U64 gate=idtr_base+vec*16,off,sel;
  off=RdMem(gate,2)|RdMem(gate+6,2)<<16|RdMem(gate+8,4)<<32;
  sel=RdMem(gate+2,2);
  IntFrame(reg[4],rfl);
  rfl&=~F_IF;
  g_cs=sel;rip=off;
}

#include "Fpu"

U0 Fx(U64 a,Bool restore)
{//FXSAVE and FXRSTOR. An x87 slot holds F64 bits in its low half.
  I64 i,at;
  U64 *p;
  if (restore) {
    x87_cw=RdMem(a,2);x87_sw=RdMem(a+2,2);
  } else {
    WrMem(a,2,x87_cw);WrMem(a+2,2,x87_sw);WrMem(a+24,4,0x1F80);
  }
  for (i=0;i<40;i++) {
    if (i<8) {
      p=&fpr[i];at=32+i*16;
    } else {
      p=&xmm_lo[i/2-4];at=96+i*8;
      if (i&1) p=&xmm_hi[i/2-4];
    }
    if (restore) *p=RdMem(a+at,8);
    else WrMem(a+at,8,*p);
  }
}

U0 Op0F(I64 op2,I64 sz)
{//The two-byte opcodes X86Step leaves to the interpreter.
  U64 a,*msr,*lim;
  I64 d;
  switch (op2) {
    case 0xBC: case 0xBD: //BSF and BSR leave the destination on zero.
      DecodeModRM;a=RdRM(sz);
      if (!a) rfl|=F_ZF;
      else {
	rfl&=~F_ZF;
	if (op2&1) WrReg(rg,sz,Bsr(a));
	else WrReg(rg,sz,Bsf(a));
      }
      break;
    case 0x31: reg[0]=tsc.u32[0];reg[2]=tsc>>32; break; //RDTSC.
    case 0x30: //WRMSR.
      if (msr=MsrPtr(reg[1])) *msr=reg[2]<<32|reg[0].u32[0];
      break;
    case 0xA2: CpuId; break;
    case 0x01: //SGDT, SIDT, LGDT and LIDT.
      DecodeModRM;d=rg&7;
      if (!isMem || d>3) break;
      msr=&gdtr_base;lim=&gdtr_limit;
      if (d&1) {msr=&idtr_base;lim=&idtr_limit;}
      if (d&2) {*lim=RdMem(ea,2);*msr=RdMem(ea+2,8);}
      else {WrMem(ea,2,*lim);WrMem(ea+2,8,*msr);}
      break;
    case 0x09: break; //WBINVD.
    case 0xAE: //FXSAVE and FXRSTOR. Register forms are fences.
      DecodeModRM;
      if (isMem && rg&7<2) Fx(ea,rg&1);
      break;
    default:
      g_badop=0x0F00|op2;halted=2;
      HemuLog("BADOP0F op2=%X rip=%X\n",op2,rip);
  }
}

#include "Video"
#include "Render"

//X86Step's helpers here compute at once. JitStep.HC has the translator's.
#define Const
#define Peek	 mem[rip]
#define Here	 rip
#define FlagsGet rfl
#define FlagsSet rfl=2|~0x10000&
#define Jump	 rip=
#define JumpRel	 rip+=
#define RspAdd	 reg[4]+=
#define StkChk	 //The translator checks the stack range here.

U0 Branch(I64 cc,I64 disp)
{
  if (Cond(cc)) rip+=disp;
}

U64 Select(Bool cond,U64 a,U64 b)
{
  if (cond) return a;
  return b;
}

U0 FlagBit(I64 bit,Bool on)
{
  if (on) rfl|=bit;
  else rfl&=~bit;
}

#include "X86Step"

U0 Step()
{//One instruction. The render shortcut may replace a whole guest call.
  U64 op,a,fault_rip=rip;
  I64 sz,stk=8;

  if (render_fast && render_gate[rip&0xFFFF] && RenderTry)
    return;
  if (g_capture_gate[rip&0xFFFF]) {
    if (rip==g_capture_text)
      CaptureBuf(GuestU64(GuestU64(guest.gr_dc2)+of_dc.body),FALSE);
    if (rip==g_capture_rip)
      VideoCapture;
  }
  pfx66=0;repf=0;g_segbase=0;lockf=0;op=Fetch8;
  while (g_pfx[op]) { //One table lookup finds a legacy prefix.
    switch (op) {
      case 0x66: pfx66=1; break;
      case 0xF3: repf=1; break;
      case 0xF2: repf=2; break;
      case 0x64: g_segbase=msr_fsbase; break;
      case 0x65: g_segbase=msr_gsbase; break;
      case 0xF0: lockf=1; break;
    }
    op=Fetch8;
  }
  if (0x40<=op<=0x4F) {rex=op;op=Fetch8;}
  else rex=0;
  if (rex&8) sz=8;
  else if (pfx66) sz=stk=2;
  else sz=4;
  if (op==0x0F) op=0x100|Fetch8;
  if (lockf && !AtomOp(op)) { AtomFault; return; }
  if (X86Step(op,sz,fault_rip))
    return;
  switch (op) {
    case 0xF4: halted=1; break;
    case 0xD8...0xDF: //x87 escapes.
      a=mem[rip];
      if (!OpX87(op)) {
	g_badop=op<<8|a;halted=2;
	HemuLog("BADOPX87 op=%X rip=%X\n",g_badop,rip);
      }
      break;
    case 0x100...0x1FF: Op0F(op&255,sz); break;
    case 0x86: sz=1;
    case 0x87: DecodeModRM;RmRmw(12,RdReg(rg,sz),sz); break;
    case 0xC9: //LEAVE.
      reg[4]=reg[5];WrReg(5,stk,StkPop(stk));
      break;
    case 0xD7: //XLAT.
      reg[0].u8[0]=RdMem(reg[3]+reg[0].u8[0]+g_segbase,1);
      break;
    case 0x6C...0x6F: if (sz==8) sz=4; //INS/OUTS have no 64-bit operand.
    case 0xA4...0xA7: case 0xAA...0xAF:
      if (!(op&1)) sz=1;
      DoStr(op,sz);
      break;
    case 0xE2: a=FetchImm(1);if (--reg[1]) rip+=a; break; //LOOP.
    case 0xE4...0xE7: case 0xEC...0xEF: //IN and OUT, immediate port or DX.
      if (op&8) a=reg[2].u16[0]; else a=Fetch8;
      if (!(op&1)) sz=1;
      if (op&2) IoOutWidth(a,RdReg(0,sz),sz);
      else WrReg(0,sz,IoInWidth(a,sz));
      break;
    case 0xCD: DoInt(Fetch8); break; //INT n.
    case 0xCF: //IRETQ.
      rip=StkPop;g_cs=StkPop;rfl=StkPop;a=StkPop;
      g_ss=StkPop;reg[4]=a;
      break;
    default:
      g_badop=op;halted=2;
      HemuLog("BADOP op=%X rip=%X b=%X %X %X %X\n",op,rip,
	    mem[rip-2],mem[rip-1],mem[rip],mem[rip+1]);
  }
}

#include "GuestCall" //Host calls into the guest. Run below hooks them.

Bool CoreAttach()
{//Hands this core's state to the host's JIT. TRUE if the host has one.
  Bool res=__jit_state(&reg[0],&rfl,&rip);
  __jit_x87(&fpr[0],&fsp,&x87_sw);
  __jit_seg(&msr_fsbase,&msr_gsbase,&tsc,&x87_cw,&xmm_lo[0],&xmm_hi[0]);
  if (MyCore)
    __jit_slots(NULL,&render_fast,render_gate);
  else
    __jit_slots(g_jit_slots,&render_fast,render_gate);
  return res;
}

U64 CpuFault(I64 which=0)
{//First stopped CPU: packed core/reason or its instruction pointer.
  I64 i;
  for (i=0;i<g_ncore;i++)
    if (g_cpu_st[i].f_halted>=2) {
      if (which) return g_cpu_st[i].f_rip;
      return i<<8|g_cpu_st[i].f_halted;
    }
  return 0;
}

I64 RunCore(I64 budget)
{//AP instruction budget without core zero's device ticks.
//A fault remains stopped until the machine is restored or restarted.
  I64 start=icount,lim=icount+budget,ip,b,poll=0;
  while (icount<lim) {
    if (poll<=0) {
      if (g_ncore>1 && !__bus_poll) break;
      poll=64;
    }
    if (halted>=2)
      return -halted;
    //Taking the vector in one exchange leaves later IPIs in the mailbox.
    if (rfl&F_IF && (ip=__a_xchg64(&g_ipi_pending[MyCore],0))) {
      halted=0;
      DoInt(ip&0xFF);
    }
    if (halted==1)
      break;
    b=0;
    if (!g_capture_gate[rip&0xFFFF])
      b=__ap_run(rip,lim-icount);
    if (!b) {
      Step;
      b=1;
    }
    icount+=b;
    poll-=b;
  }
  return icount-start;
}

I64 JitCacheCompile(I64 pc)
{
  I64 cnt=__jit_compile(pc);
  CJitSlot *s=&g_jit_slots[JitSlotNum(pc)];
  s->page=JitSlotPage(pc);s->state=JIT_BOUND+cnt;
  return cnt;
}

U0 Run(I64 maxi)
{//Core zero runs the devices. Other cores cannot spend its budget.
  I64 b,batch,cap,lim,vec,warm;
  CJitSlot *slot;
  Bool pending;
  g_win_run=TRUE;
  while ((icount<maxi || g_win_surface) && halted<2) {
    lim=maxi;
    batch=64;
    if (g_win_surface) {
      lim=g_win_start+WIN_SURFACE_LIMIT;
      if (halted || rfl&F_IF || icount>=lim) {
	halted=4;
	break;
      }
      batch=1;
    }
    if (g_ncore>1 && !__bus_poll) break;
    pending=PicPending;
    if (pending && rfl&F_IF) {
      halted=0;
      vec=PicNext;
      if (vec>=0) DoInt(vec);
    }
    if (g_gc_state==GC_PENDING && rfl&F_IF) {
      g_win_run=FALSE;
      GuestCallRun;
      g_win_run=TRUE;
    }
    cap=MinI64(lim-icount,TimeTickWait);
    if (cap<=0)
      break;
    if (halted==1) {
      b=cap;
      time_idle+=cap;
    } else {
      b=0;
      if (g_jit_on && !g_capture_gate[rip&0xFFFF]) {
	slot=&g_jit_slots[JitSlotNum(rip)];
	warm=JitSlotWarm(slot,rip,65);
	if (warm>0) {
	  if ((pending || g_win_surface) && !(rfl&F_IF)) b=__jit_dispatch(-cap);
	  else b=__jit_dispatch(cap);
	} else if (warm<0)
	  JitCacheCompile(rip);
      }
      if (!b) {
	batch=MinI64(batch,cap);
	while (b<batch) {
	  Step;
	  b++;
	  if (halted || g_win_surface || pending && rfl&F_IF)
	    break;
	  if (g_jit_on) {
	    warm=JitSlotWarm(&g_jit_slots[JitSlotNum(rip)],rip,65);
	    if (warm<0) warm=JitCacheCompile(rip);
	    if (warm>0) break;
	  }
	}
      }
    }
    icount+=b;
    TimeRun(b);
  }
  if (g_win_surface) halted=4;
  g_win_run=FALSE;
}
