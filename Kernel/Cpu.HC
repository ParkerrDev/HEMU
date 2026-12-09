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

#define F_CF 0x0001
#define F_PF 0x0004
#define F_AF 0x0010
#define F_ZF 0x0040
#define F_SF 0x0080
#define F_IF 0x0200
#define F_DF 0x0400
#define F_OF 0x0800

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

#include "X86Decode"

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

U0 Op0F(I64 sz)
{//Two-byte opcodes.
  U64 op2=Fetch8,a,b,*msr,*lim;
  I64 d;
  if (lockf && !AtomOp(0x100|op2)) {
    AtomFault;
    return;
  }
  switch (op2) {
    case 0x80...0x8F: //Jcc rel32.
      d=FetchImm(4);
      if (Cond(op2&15)) rip+=d;
      break;
    case 0x90...0x9F: DecodeModRM;WrRM(1,Cond(op2&15)); break;
    case 0x40...0x4F: //CMOVcc writes a dword destination even when false.
      DecodeModRM;a=RdRM(sz);
      if (!Cond(op2&15)) a=RdReg(rg,sz);
      WrReg(rg,sz,a);
      break;
    case 0xB6: case 0xB7: case 0xBE: case 0xBF: //MOVZX and MOVSX.
      DecodeModRM;d=op2&1+1;a=RdRM(d)&SizeMask(d);
      if (op2&8) a=SignExtTo64(a,d);
      WrReg(rg,sz,a);
      break;
    case 0xBC: case 0xBD: //BSF and BSR leave the destination on zero.
      DecodeModRM;a=RdRM(sz);
      if (!a) rfl|=F_ZF;
      else {
	rfl&=~F_ZF;
	if (op2&1) WrReg(rg,sz,Bsr(a));
	else WrReg(rg,sz,Bsf(a));
      }
      break;
    case 0xAF:
      DecodeModRM;
      WrReg(rg,sz,MulRes(RdReg(rg,sz),RdRM(sz),sz,TRUE));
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
    case 0xA3: case 0xAB: case 0xB3: case 0xBB: //BT, BTS, BTR and BTC.
      DecodeModRM;DoBit(op2>>3&3,RdReg(rg,sz),sz);
      break;
    case 0xBA:
      DecodeModRM(1);b=Fetch8&(sz*8-1);DoBit(rg&7-4,b,sz);
      break;
    default:
      g_badop=0x0F00|op2;halted=2;
      HemuLog("BADOP0F op2=%X rip=%X\n",op2,rip);
  }
}

#include "Video"
#include "Render"

U0 Step()
{//One instruction. The render shortcut may replace a whole guest call.
  U64 op,a,b,r,fault_rip=rip;
  I64 sz,stk_size=8,d,opn,r2,imm;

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
  else if (pfx66) sz=stk_size=2;
  else sz=4;

  if (lockf && !AtomOp(op)) { AtomFault; return; }
  if (op<0x40 && op&7<=5) {
    if (!(op&1)) sz=1;
    opn=op>>3;
    if (op&7<2) {
      DecodeModRM;
      RmRmw(opn,RdReg(rg,sz),sz);
    } else {
      if (op&4) {
	r2=0;b=FetchImm(sz);
      } else {
	DecodeModRM;
	r2=rg;b=RdRM(sz);
      }
      r=Arith(opn,RdReg(r2,sz),b,sz);
      if (opn!=7) WrReg(r2,sz,r);
    }
    return;
  }
  if (0x88<=op<=0x8B) { //MOV r/m,r and MOV r,r/m.
    if (!(op&1)) sz=1;
    DecodeModRM;
    if (op&2) WrReg(rg,sz,RdRM(sz));
    else WrRM(sz,RdReg(rg,sz));
    return;
  }

  switch (op) {
    case 0x90: break;
    case 0xF4: halted=1; break;
    case 0xD8...0xDF: //x87 escapes.
      b=mem[rip];
      if (!OpX87(op)) {
	g_badop=op<<8|b;halted=2;
	HemuLog("BADOPX87 op=%X rip=%X\n",g_badop,rip);
      }
      break;
    case 0xF9: rfl|=F_CF; break; //STC, in Demo/Asm/AsmAndC3.
    case 0xFC: rfl&=~F_DF; break; //CLD.
    case 0xFD: rfl|=F_DF; break; //STD.
    case 0x0F: Op0F(sz); break;
    case 0x80: sz=1;
    case 0x81: case 0x83: //Group 1 with an immediate.
      d=X86ImmLen(sz);
      if (op==0x83) d=1;
      DecodeModRM(d);RmRmw(rg&7,FetchImm(d),sz);
      break;

    case 0x84: sz=1;
    case 0x85: DecodeModRM;Arith(4,RdRM(sz),RdReg(rg,sz),sz); break;
    case 0xA8: sz=1;
    case 0xA9: b=FetchImm(sz);Arith(4,RdReg(0,sz),b,sz); break;

    case 0x86: DecodeModRM; RmRmw(12,RdReg(rg,1),1); break;
    case 0x87: DecodeModRM; RmRmw(12,RdReg(rg,sz),sz); break;
    case 0xC6: sz=1;
    case 0xC7: //MOV r/m,imm. A qword takes a sign-extended dword.
      DecodeModRM(X86ImmLen(sz));WrRM(sz,FetchImm(sz));
      break;
    case 0x8D: DecodeModRM;WrReg(rg,sz,ea); break; //LEA.
    case 0x63: //MOVSXD. REX.W widens a dword; 66 selects a word.
      DecodeModRM;d=X86ImmLen(sz);
      WrReg(rg,sz,SignExtTo64(RdRM(d),d));
      break;
    case 0x9C: StkPush(rfl); break; //PUSHFQ.
    case 0x9D: rfl=StkPop&~0x10000|2; break; //POPFQ.
    case 0x8F:
      b=DecodeModRM;
      if (rg&7) {g_badop=0x8F;halted=2;}
      else {
	a=StkPop(stk_size);
	if (b) ea+=stk_size;
	WrRM(stk_size,a);
      }
      break;
    case 0x69: case 0x6B: //IMUL r,r/m,imm.
      d=X86ImmLen(sz);
      if (op==0x6B) d=1;
      DecodeModRM(d);
      a=RdRM(sz);imm=FetchImm(d);
      WrReg(rg,sz,MulRes(a,imm,sz,TRUE));
      break;

    case 0xB0...0xB7: sz=1;
    case 0xB8...0xBF:
      if (sz==8) {
	a=*(mem+rip)(U64 *);rip+=8;
      } else a=FetchImm(sz);
      WrReg(op&7|rex_base,sz,a);
      break;

    case 0xC0...0xC1: case 0xD0...0xD3: //Group 2 by imm8, one or CL.
      if (!(op&1)) sz=1;
      DecodeModRM(op<0xD0);
      if (op<0xD0) d=Fetch8;
      else if (op&2) d=reg[1].u8[0];
      else d=1;
      DoShift(rg&7,d,sz);
      break;
    case 0xD7: //XLAT.
      reg[0].u8[0]=RdMem(reg[3]+reg[0].u8[0]+g_segbase,1);
      break;

    //Only Group 3 TEST has an immediate following the displacement.
    case 0xF6: case 0xF7:
      if (op==0xF6) sz=1;
      d=0; if (mem[rip]>>3&7<=1) d=X86ImmLen(sz);
      DecodeModRM(d);Grp3(sz,fault_rip);
      break;

    case 0xFE: sz=1;
    case 0xFF:
      DecodeModRM;
      d=rg&7;
      if (d<2) RmRmw(8+d,0,sz);
      else if (op==0xFE) {g_badop=op;halted=2;}
      else if (lockf) AtomFault;
      else if (d==2) {a=RdRM(8);StkPush(rip);rip=a;}
      else if (d==4) rip=RdRM(8);
      else if (d==6) StkPush(RdRM(stk_size),stk_size);
      else {g_badop=op;halted=2;}
      break;

    case 0x50...0x5F: //PUSH/POP register, including RSP itself.
      r2=op&7|rex_base;
      if (op&8) WrReg(r2,stk_size,StkPop(stk_size));
      else StkPush(RdReg(r2,stk_size),stk_size);
      break;
    case 0x68: case 0x6A:
      if (op==0x6A) a=FetchImm(1);
      else a=FetchImm(stk_size);
      StkPush(a,stk_size);
      break;
    case 0xC9:
      reg[4]=reg[5];WrReg(5,stk_size,StkPop(stk_size));
      break;
    case 0x99: WrReg(2,sz,SignExtTo64(reg[0],sz)>>63); break; //CWD/CDQ/CQO.

    case 0x6C...0x6F: if (sz==8) sz=4; //INS/OUTS have no 64-bit operand.
    case 0xA4...0xA7: case 0xAA...0xAF:
      if (!(op&1)) sz=1;
      DoStr(op,sz);
      break;
    case 0x70...0x7F: //Jcc rel8.
      d=FetchImm(1);
      if (Cond(op&15)) rip+=d;
      break;
    case 0xEB: d=FetchImm(1);rip+=d; break;
    case 0xE2: d=FetchImm(1);if (--reg[1]) rip+=d; break; //LOOP.
    case 0xE9: d=FetchImm(4);rip+=d; break;
    case 0xE8: d=FetchImm(4);StkPush(rip);rip+=d; break;
    case 0xC2: d=RdMem(rip,2);rip=StkPop;reg[4]+=d; break; //RET imm16.
    case 0xC3: rip=StkPop; break;

    case 0xFA: rfl&=~F_IF; break; //CLI.
    case 0xFB: rfl|=F_IF; break; //STI.
    case 0xE4...0xE7: case 0xEC...0xEF: //IN and OUT, immediate port or DX.
      if (op&8) d=reg[2].u16[0]; else d=Fetch8;
      if (!(op&1)) sz=1;
      if (op&2) IoOutWidth(d,RdReg(0,sz),sz);
      else WrReg(0,sz,IoInWidth(d,sz));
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

U64 RamBase()
{//Where guest RAM starts in this program's memory.
  return mem;
}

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
