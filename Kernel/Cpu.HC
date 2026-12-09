#include "Host"                  // the host contract: every import hemu makes (see Host.HC)
#include "Core"                  // per-core CPU state + SMP/guest-call scaffolding shared by every entry

U8 *mem;                            // guest RAM (MAlloc'd so the snapshot can use 100s of MB)
U64 mem_size;                       // bytes of guest RAM; anything >= this is MMIO (LAPIC/HPET/IOAPIC)
U8 g_pfx[256];                       // prefix-byte lookup (1 = legacy prefix) - skips an 11-way compare per instr
#include "Sym" //HEMU finds what it needs in the guest by name.

U8 *g_desk;                          // last COMPLETE frame (desktop + the OS's own cursor), captured tear-free
I64 g_desk_ready,g_desk_seq,g_present_seq; U64 g_capture_rip,g_capture_text;
U64 g_jit_on;                        // 0 = pure interpreter (zero-init; a JIT host sets it 1 after wiring __jit_*).
#include "JitSlot"
CJitSlot g_jit_slots[65536];
U8 g_capture_gate[65536];
U64 g_badop;
// system state: control regs, descriptor tables, MSRs, TSC, code/stack segments
U64 cr0, cr2, cr3, cr4, cr8, g_cs, g_ss; U64 idtr_base, idtr_limit, gdtr_base, gdtr_limit;
U64 msr_efer, msr_star, msr_lstar, msr_sfmask, msr_kgsbase, msr_apic;   // msr_fsbase/msr_gsbase moved into CCpuState (per-core)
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

U64 Fetch8()  {return mem[rip++];}
U64 Fetch64() {rip+=8;return RdMem(rip-8,8);}
I64 FetchS8() {return *(mem+rip++)(I8 *);}
I64 FetchS32() {rip+=4;return *(mem+rip-4)(I32 *);}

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
{//A qword arithmetic immediate is a sign-extended dword.
  if (size==1) return FetchS8;
  if (size==2) {rip+=2;return RdMem(rip-2,2);}
  return FetchS32;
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

U64 RdRM(I64 sz) { if (isMem) return RdMem(ea, sz); return RdReg(rm, sz); }
U0  WrRM(I64 sz, U64 v) { if (isMem) WrMem(ea, sz, v); else WrReg(rm, sz, v); }

#include "Atom"
#include "Shift"

U0 DoShld(Bool left,U64 src,I64 cnt,I64 size)
{//SHLD and SHRD use the other register for the incoming bits.
  U64 dst,res,mask=SizeMask(size),carry;
  I64 bits=size*8;
  if (size==8) cnt&=63;
  else cnt&=31;
  if (!cnt) {
    if (!isMem && size==4) reg[rm]=reg[rm].u32[0];
    return;
  }
  dst=RdRM(size)&mask;src&=mask;
  if (left) {
    res=(dst<<cnt|src>>(bits-cnt))&mask;
    carry=dst>>(bits-cnt)&1;
  } else {
    res=(dst>>cnt|src<<(bits-cnt))&mask;
    carry=dst>>(cnt-1)&1;
  }
  WrRM(size,res);SetZSP(res,size);
  rfl=rfl&~F_CF|carry;
  if (cnt==1) rfl=rfl&~F_OF|((dst^res)>>(bits-1)&1)<<11;
}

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
	bytes<=mem_size-dst && (op==0xAA || op==0xA4 && src<mem_size && bytes<=mem_size-src)) {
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
{
  if (index==0x1B) return &msr_apic;
  if (index==0xC0000080) return &msr_efer;
  if (index==0xC0000081) return &msr_star;
  if (index==0xC0000082) return &msr_lstar;
  if (index==0xC0000084) return &msr_sfmask;
  if (index==0xC0000100) return &msr_fsbase;
  if (index==0xC0000101) return &msr_gsbase;
  if (index==0xC0000102) return &msr_kgsbase;
  return NULL;
}
#include "CpuId"
U0 Grp7()                                         // 0F 01 /digit: LGDT/LIDT/SGDT/SIDT
{
  I64 d = rg & 7; if (!isMem) return;
  if      (d == 2) { gdtr_limit = RdMem(ea, 2); gdtr_base = RdMem(ea + 2, 8); }
  else if (d == 3) { idtr_limit = RdMem(ea, 2); idtr_base = RdMem(ea + 2, 8); }
  else if (d == 0) { WrMem(ea, 2, gdtr_limit); WrMem(ea + 2, 8, gdtr_base); }
  else if (d == 1) { WrMem(ea, 2, idtr_limit); WrMem(ea + 2, 8, idtr_base); } }
U0 DoInt(I64 vec)
{//An interrupt in long mode saves the full stack frame.
  U64 gate=idtr_base+vec*16,off,sel;
  off=RdMem(gate,2)|RdMem(gate+6,2)<<16|RdMem(gate+8,4)<<32;
  sel=RdMem(gate+2,2);
  IntFrame(reg[4],rfl);
  rfl&=~F_IF;
  g_cs=sel;rip=off;
}

U0 DoIret()                                       // IRETQ: pop RIP, CS, RFLAGS, RSP, SS
{ U64 newsp; rip   = RdMem(reg[4] + 0, 8); g_cs  = RdMem(reg[4] + 8, 8); rfl   = RdMem(reg[4] + 16, 8); newsp = RdMem(reg[4] + 24, 8); g_ss  = RdMem(reg[4] + 32, 8); reg[4] = newsp; }

#include "Fpu"

U64 RdXmm64()        { if (isMem) return RdMem(ea, 8); return xmm_lo[rm]; }  // low 64 of xmm/m64

// The scheduler saves/restores FPU+SSE state across task switches with these. The
// XMM half MUST be exact (HolyC F64 math lives in SSE2 - a task resumed with stale
// XMM computes garbage, e.g. the WinMgr's refresh timing). x87 regs round-trip as
// F64 bits in the low 8 bytes of each 16-byte slot (they're empty at task start).
U0 DoFxsave(U64 a)
{
  I64 i;
  WrMem(a + 0, 2, x87_cw); WrMem(a + 2, 2, x87_sw); WrMem(a + 24, 4, 0x1F80);  // FCW/FSW/MXCSR
  for (i = 0; i < 8; i++)  WrMem(a + 32 + i * 16, 8, fpr[i](U64));        // x87 ST(i)
  for (i = 0; i < 16; i++) { WrMem(a + 160 + i * 16, 8, xmm_lo[i]); WrMem(a + 160 + i * 16 + 8, 8, xmm_hi[i]); }  // XMM
}
U0 DoFxrstor(U64 a)
{ I64 i; x87_cw = RdMem(a + 0, 2); x87_sw = RdMem(a + 2, 2); for (i = 0; i < 8; i++)  fpr[i] = RdMem(a + 32 + i * 16, 8)(F64); for (i = 0; i < 16; i++) { xmm_lo[i] = RdMem(a + 160 + i * 16, 8); xmm_hi[i] = RdMem(a + 160 + i * 16 + 8, 8); } }

U0 Op0F(I64 sz)
{
  U64 op2, a, b, v,*msr; I64 cc,d,isz,dst,src,width; Bool load; F64 *xmm=&xmm_lo[0],fy; op2 = Fetch8();
  if (lockf && !AtomOp(0x100|op2)) { AtomFault; return; }
  if (op2 >= 0x80 && op2 <= 0x8F) { cc = op2 - 0x80; d = FetchS32; if (Cond(cc)) rip += d; return; }
  if (op2 >= 0x90 && op2 <= 0x9F) { cc = op2 - 0x90; DecodeModRM(); WrRM(1,Cond(cc)); return; }
  if (op2 >= 0x40 && op2 <= 0x4F) { cc = op2 - 0x40; DecodeModRM(); a = RdRM(sz); if (Cond(cc)) WrReg(rg, sz, a); else if (sz==4) WrReg(rg,4,RdReg(rg,4)); return; }  // CMOVcc
  switch (op2) {
    case 0x1F: DecodeModRM(); break;                                              // multi-byte NOP
    case 0xB6: DecodeModRM(); WrReg(rg, sz, RdRM(1) & 0xFF); break;               // MOVZX r, r/m8
    case 0xB7: DecodeModRM(); WrReg(rg, sz, RdRM(2) & 0xFFFF); break;             // MOVZX r, r/m16
    case 0xBE: DecodeModRM(); WrReg(rg, sz, SignExtTo64(RdRM(1), 1)); break;      // MOVSX r, r/m8
    case 0xBF: DecodeModRM(); WrReg(rg, sz, SignExtTo64(RdRM(2), 2)); break;      // MOVSX r, r/m16
    case 0xBC: case 0xBD: //BSF and BSR leave the destination on zero.
      DecodeModRM;
      a=RdRM(sz);
      if (!a) rfl|=F_ZF;
      else {
	rfl&=~F_ZF;
	if (op2==0xBC) WrReg(rg,sz,Bsf(a));
	else WrReg(rg,sz,Bsr(a));
      }
      break;
    case 0xAF:
      DecodeModRM;
      WrReg(rg,sz,MulRes(RdReg(rg,sz),RdRM(sz),sz,TRUE));
      break;
    case 0x6E: case 0x7E:
      if (op2==0x6E || repf!=1) { //MOVD/MOVQ through a general register.
	DecodeModRM;isz=4;if (rex&8) isz=8;
	if (op2==0x6E) {xmm_lo[rg]=RdRM(isz)&SizeMask(isz);xmm_hi[rg]=0;}
	else WrRM(isz,xmm_lo[rg]&SizeMask(isz));
	break;
      } //F3 0F 7E takes its source from XMM or memory.
    case 0x10: case 0x11: case 0x28: case 0x29: case 0x6F: case 0x7F: case 0xD6:
      DecodeModRM;dst=rg;src=rm;width=16;
      if (op2==0x7E || op2==0xD6) width=8;
      else if (op2<=0x11 && repf) width=repf*4;
      load=op2==0x6F || !(op2&1) && op2!=0xD6;
      if (isMem) {
	if (load) {
	  if (width==4) xmm_lo[dst]=RdMem(ea,4)&0xFFFFFFFF;
	  else xmm_lo[dst]=RdMem(ea,8);
	  if (width==16) xmm_hi[dst]=RdMem(ea+8,8);
	  else xmm_hi[dst]=0;
	} else {
	  if (width==4) WrMem(ea,4,xmm_lo[dst].u32[0]);
	  else WrMem(ea,8,xmm_lo[dst]);
	  if (width==16) WrMem(ea+8,8,xmm_hi[dst]);
	}
      } else {
	if (!load) {dst=rm;src=rg;}
	if (width==4) xmm_lo[dst].u32[0]=xmm_lo[src];
	else xmm_lo[dst]=xmm_lo[src];
	if (width==16) xmm_hi[dst]=xmm_hi[src];
	else if (op2==0xD6 || op2==0x7E) xmm_hi[dst]=0;
      }
      break;
    case 0x2A: case 0x2C: case 0x2D: //Scalar integer/double conversions.
      DecodeModRM;isz=4;if (rex&8) isz=8;
      if (op2==0x2A) xmm[rg]=ToF64(SignExtTo64(RdRM(isz),isz));
      else WrReg(rg,isz,F64ToInt(RdXmm64()(F64)));
      break;
    case 0x51: DecodeModRM;xmm[rg]=Sqrt(RdXmm64()(F64)); break;
    case 0x58: DecodeModRM;xmm[rg]+=RdXmm64()(F64); break;
    case 0x59: DecodeModRM;xmm[rg]*=RdXmm64()(F64); break;
    case 0x5C: DecodeModRM;xmm[rg]-=RdXmm64()(F64); break;
    case 0x5E: DecodeModRM;xmm[rg]/=RdXmm64()(F64); break;
    case 0x5D: case 0x5F: //MINSD and MAXSD.
      DecodeModRM;fy=RdXmm64()(F64);
      if (op2==0x5D && fy<xmm[rg] || op2==0x5F && fy>xmm[rg]) xmm[rg]=fy;
      break;
    case 0x2E: case 0x2F: //UCOMISD/COMISD.
      DecodeModRM;
      rfl=rfl&~(F_ZF|F_PF|F_CF|F_SF|F_OF|F_AF)|FCompare(xmm[rg],RdXmm64()(F64));
      break;
    case 0x57: case 0xEF: DecodeModRM();                                  // XORPS/XORPD / PXOR (128)
      if (isMem) { xmm_lo[rg] ^= RdMem(ea, 8); xmm_hi[rg] ^= RdMem(ea + 8, 8); } else { xmm_lo[rg] ^= xmm_lo[rm]; xmm_hi[rg] ^= xmm_hi[rm]; }
      break;

    case 0x20: DecodeModRM(); if (rg==0) reg[rm]=cr0; else if (rg==2) reg[rm]=cr2; else if (rg==3) reg[rm]=cr3; else if (rg==4) reg[rm]=cr4; else if (rg==8) reg[rm]=cr8; else reg[rm]=0; break; // MOV r,CR
    case 0x22: DecodeModRM(); if (rg==0) cr0=reg[rm]; else if (rg==2) cr2=reg[rm]; else if (rg==3) cr3=reg[rm]; else if (rg==4) cr4=reg[rm]; else if (rg==8) cr8=reg[rm]; break;             // MOV CR,r
    case 0x21: DecodeModRM(); reg[rm]=0; break;                          // MOV r,DR (stub: debug regs read 0)
    case 0x23: DecodeModRM(); break;                                     // MOV DR,r (stub)
    case 0x31: reg[0]=tsc.u32[0];reg[2]=tsc>>32; break;                        // RDTSC
    case 0x30: case 0x32: //WRMSR and RDMSR.
      msr=MsrPtr(reg[1]);
      if (op2==0x30) {
	if (msr) *msr=reg[2]<<32|reg[0].u32[0];
      } else {
	v=0; if (msr) v=*msr;
	reg[0]=v.u32[0];reg[2]=v>>32;
      }
      break;
    case 0xA2: CpuId; break;
    case 0x01: DecodeModRM(); Grp7(); break;                            // LGDT/LIDT/SGDT/SIDT
    case 0x05: break;                                                    // SYSCALL (stub)
    case 0x09: break;                                                    // WBINVD
    case 0x0B: g_badop=0x0F0B; halted=2; break;                          // UD2
    case 0x18: DecodeModRM(); break;                                     // PREFETCH
    case 0xAE: DecodeModRM();                                            // FXSAVE/FXRSTOR/{L,S}DMXCSR/fences
      if (isMem) { if      ((rg & 7) == 0) DoFxsave(ea); else if ((rg & 7) == 1) DoFxrstor(ea); else if ((rg & 7) == 3) WrMem(ea, 4, 0x1F80);
      }                                                                 // register form = {L,M,S}FENCE: no-op
      break;
    case 0xA3: case 0xAB: case 0xB3: case 0xBB: //BT, BTS, BTR, BTC.
      DecodeModRM;DoBit(op2>>3&3,RdReg(rg,sz),sz);
      break;
    case 0xBA:
      DecodeModRM(1); d=(rg&7)-4; b=Fetch8&(sz*8-1);
      DoBit(d,b,sz); break;
    case 0xB0: DecodeModRM; RmCmpXchg(1); break;
    case 0xB1: DecodeModRM; RmCmpXchg(sz); break;
    case 0xC0: DecodeModRM; RmXchg(1,TRUE); break;
    case 0xC1: DecodeModRM; RmXchg(sz,TRUE); break;
    case 0xC7:
      DecodeModRM;
      if (rex&8) RmCmpXchg16B;
      else RmCmpXchg(8,TRUE);
      break;
    case 0xC3: DecodeModRM(); WrRM(sz, RdReg(rg, sz)); break;                    // MOVNTI r/m,r
    case 0xA4...0xA5: case 0xAC...0xAD: //SHLD/SHRD r/m,r,count.
      DecodeModRM(!(op2&1));
      if (op2&1) d=reg[1].u8[0];
      else d=Fetch8;
      DoShld(!(op2&8),RdReg(rg,sz),d,sz);
      break;
    default: g_badop = 0x0F00 | op2; halted = 2; HemuLog("BADOP0F op2=%X rip=%X\n", op2, rip); break; } }

#include "Video"
#include "Render"

U0 Step()
{
  U64 op, a, b, r, fault_rip=rip; I64 sz,stk_size=8,d,opn,r2,imm;

  if (render_fast && render_gate[rip&0xFFFF] && RenderTry)
    return;
  if (g_capture_gate[rip&0xFFFF]) {
    if (rip==g_capture_text)
      CaptureBuf(GuestU64(GuestU64(guest.gr_dc2)+of_dc.body),FALSE);
    if (rip==g_capture_rip)
      VideoCapture;
  }
  pfx66=0;repf=0;g_segbase=0;lockf=0;op=Fetch8;
  while (g_pfx[op]) {                                  // legacy prefixes (one table lookup, not 11 compares)
    if (op == 0x66) pfx66 = 1; else if (op == 0xF3) repf = 1; else if (op == 0xF2) repf = 2;
    else if (op == 0x64) g_segbase = msr_fsbase;   // FS:
    else if (op == 0x65) g_segbase = msr_gsbase;   // GS:
    else if (op == 0xF0) lockf = 1;                // LOCK: make this instruction's mem RMW atomic (SMP)
    op = mem[rip]; rip++;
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
      RmArith(opn,RdReg(rg,sz),sz);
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
    case 0xF4: halted = 1; break;
    case 0xD8...0xDF: //x87 escapes.
      b=mem[rip];
      if (!OpX87(op)) {
	g_badop=op<<8|b;halted=2;
	HemuLog("BADOPX87 op=%X rip=%X\n",g_badop,rip);
      }
      break;
    case 0xFC: rfl &= ~F_DF; break;                      // CLD
    case 0xFD: rfl |= F_DF; break;                       // STD
    case 0xF8: rfl&=~F_CF; break;
    case 0xF9: rfl|=F_CF; break;
    case 0xF5: rfl^=F_CF; break;
    case 0x0F: Op0F(sz); break;

    case 0x80: DecodeModRM(1); RmArith(rg&7,Fetch8,1); break;
    case 0x83:
      DecodeModRM(1); RmArith(rg&7,FetchS8,sz); break;
    case 0x81:
      DecodeModRM(X86ImmLen(sz)); RmArith(rg&7,FetchImm(sz),sz); break;

    case 0x84: sz=1;
    case 0x85: DecodeModRM;Arith(4,RdRM(sz),RdReg(rg,sz),sz); break;
    case 0xA0: a = Fetch64(); WrReg(0, 1, RdMem(a, 1)); break;     // MOV AL, [moffs64]
    case 0xA1: a = Fetch64(); WrReg(0, sz, RdMem(a, sz)); break;   // MOV [r/e/]AX, [moffs64]
    case 0xA2: a = Fetch64(); WrMem(a, 1, RdReg(0, 1)); break;     // MOV [moffs64], AL
    case 0xA3: a = Fetch64(); WrMem(a, sz, RdReg(0, sz)); break;   // MOV [moffs64], [r/e/]AX
    case 0xA8: sz=1;
    case 0xA9: b=FetchImm(sz);Arith(4,RdReg(0,sz),b,sz); break;

    case 0x86: DecodeModRM; RmXchg(1); break;
    case 0x87: DecodeModRM; RmXchg(sz); break;
    case 0x8E: DecodeModRM(); g_seg[rg & 7] = RdRM(2); break;     // MOV Sreg, r/m16 - selector stored, ignored (flat)
    case 0x8C: DecodeModRM(); WrRM(2, g_seg[rg & 7]); break;      // MOV r/m16, Sreg
    case 0xC6: DecodeModRM(1); WrRM(1, Fetch8()); break;          // MOV r/m8, imm8
    case 0xC7: DecodeModRM(X86ImmLen(sz)); WrRM(sz,FetchImm(sz)); break;  // MOV r/m, imm (imm16 w/ 0x66, else imm32)
    case 0x8D: DecodeModRM(); WrReg(rg, sz, ea); break;          // LEA
    case 0x63: //MOVSXD. REX.W widens a dword; 66 selects a word.
      DecodeModRM;d=X86ImmLen(sz);
      WrReg(rg,sz,SignExtTo64(RdRM(d),d));
      break;
    case 0x91...0x97:  // XCHG eAX, r
      r2 = (op - 0x90) | rex_base; a = reg[0]; b = RdReg(r2, sz); WrReg(0, sz, b); WrReg(r2, sz, a); break;
    case 0x98:                                                                    // CBW / CWDE / CDQE
      WrReg(0,sz,SignExtTo64(reg[0],sz/2));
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
      if (sz==8) a=Fetch64;
      else a=FetchImm(sz);
      WrReg(op&7|rex_base,sz,a);
      break;

    case 0xC0: DecodeModRM(1); d = Fetch8();        DoShift(rg & 7, d, 1);  break;  // grp2 r/m8, imm8
    case 0xC1: DecodeModRM(1); d = Fetch8();        DoShift(rg & 7, d, sz); break;  // grp2 r/m, imm8
    case 0xD0: DecodeModRM();                      DoShift(rg & 7, 1, 1);  break;  // grp2 r/m8, 1
    case 0xD1: DecodeModRM();                      DoShift(rg & 7, 1, sz); break;  // grp2 r/m, 1
    case 0xD2: DecodeModRM(); d = RdReg(1, 1);     DoShift(rg & 7, d, 1);  break;  // grp2 r/m8, CL
    case 0xD3: DecodeModRM(); d = RdReg(1, 1);     DoShift(rg & 7, d, sz); break;  // grp2 r/m, CL
    case 0xD7: reg[0] = (reg[0] & 0xFFFFFFFFFFFFFF00) |                             // XLAT: AL = DS:[RBX+AL]
               RdMem(reg[3] + (reg[0] & 0xFF) + g_segbase, 1)&0xFF; break;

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
      if (d<2) RmUnary(d,sz);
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
      if (op==0x6A) a=FetchS8;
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
      d = FetchS8; if (Cond(op - 0x70)) rip += d; break;
    case 0xEB: d = FetchS8; rip += d; break;
    case 0xE0: d = FetchS8; reg[1]--; if (reg[1] != 0 && !(rfl & F_ZF)) rip += d; break;  // LOOPNE
    case 0xE1: d = FetchS8; reg[1]--; if (reg[1] != 0 &&  (rfl & F_ZF)) rip += d; break;  // LOOPE
    case 0xE2: d = FetchS8; reg[1]--; if (reg[1] != 0) rip += d; break; 		  // LOOP
    case 0xE3: d = FetchS8; if (reg[1] == 0) rip += d; break;				  // JRCXZ
    case 0xE9: d = FetchS32; rip += d; break;
    case 0xE8: d=FetchS32;StkPush(rip);rip+=d; break;
    case 0xC2: d=RdMem(rip,2);rip=StkPop;reg[4]+=d; break;  // RET imm16 (HolyC callee-pops)
    case 0xC3: rip=StkPop; break;

    case 0xFA: rfl &= ~F_IF; break;                                 // CLI
    case 0xFB: rfl |= F_IF; break;                                  // STI
    case 0xE4...0xE7: case 0xEC...0xEF: //IN and OUT, immediate port or DX.
      if (op&8) d=reg[2].u16[0]; else d=Fetch8;
      if (!(op&1)) sz=1;
      if (op&2) IoOutWidth(d,RdReg(0,sz),sz);
      else WrReg(0,sz,IoInWidth(d,sz));
      break;
    case 0xCC: DoInt(3); break; 			      // INT3
    case 0xCD: d = Fetch8(); DoInt(d); break;		      // INT n
    case 0xCF: DoIret(); break;                                     // IRETQ

    default: g_badop = op; halted = 2; HemuLog("BADOP op=%X rip=%X b=%X %X %X %X\n", op, rip, mem[rip-2], mem[rip-1], mem[rip], mem[rip+1]); break; } }

#include "GuestCall"               // host-injected guest calls (backend execution API); needs Step(), hooks into Run() below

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
  s->page=pc>>16;s->state=JIT_BOUND+cnt;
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
          if (halted || g_win_surface || (pending && rfl&F_IF))
            break;
	  if (g_jit_on) {
	    slot=&g_jit_slots[JitSlotNum(rip)];
	    if (JitSlotCnt(slot,rip)>0) break;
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

U0 Reset()
{
  I64 i; DevRst; for (i = 0; i < 16; i++) reg[i] = 0; rip = 0; rfl = 0; halted = 0; icount = 0; g_badop = 0; reg[4] = 0x100000; cr0 = 0; cr2 = 0; cr3 = 0; cr4 = 0; cr8 = 0; g_cs = 0x08; g_ss = 0x10; idtr_base = 0; idtr_limit = 0; gdtr_base = 0; gdtr_limit = 0; tsc = 0;
  for (i = 0; i < 16; i++) { xmm_lo[i] = 0; xmm_hi[i] = 0; }
}
