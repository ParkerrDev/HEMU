//The integer instructions, written once for both engines. Cpu.HC compiles
//this with the interpreter's helpers, which compute each value at once.
//JitStep.HC compiles it with helpers of the same names that emit the
//WebAssembly computing it later: a value is then a local or the operand
//stack, and Arith leaves its flags pending until something reads them.
//So each value is used once, and one argument at most emits code.

Bool X86Step(I64 op,I64 sz,U64 start)
{//FALSE leaves op to the caller. A 0F opcode has 0x100 added.
  I64 lo=op&7,stk=8,d,r2=0,a,b,r,h;
  if (sz==2) stk=2;
  if (op<0x40 && lo<=5 || 0x84<=op<=0x85 || 0xA8<=op<=0xA9) {
    if (!(op&1)) sz=1;
    d=op>>3;
    if (op>=0x84) d=4; //TEST is AND without the write.
    if (op<0x40 && lo<2) {
      DecodeModRM;b=RdReg(rg,sz);RmRmw(d,b,sz);
      return TRUE;
    }
    if (op<0x40 && lo<4 || 0x84<=op<=0x85) {DecodeModRM;r2=rg;}
    a=RdReg(r2,sz);
    if (op<0x40 && lo>=4 || op>=0xA8) b=Const(FetchImm(sz));
    else b=RdRM(sz);
    r=Arith(d,a,b,sz);
    if (op<0x40 && d!=7) WrReg(r2,sz,r);
    return TRUE;
  }
  if (0x88<=op<=0x8B) {
    if (!(op&1)) sz=1;
    DecodeModRM;
    if (op&2) WrReg(rg,sz,RdRM(sz));
    else WrRM(sz,RdReg(rg,sz));
    return TRUE;
  }
  switch (op) {
    case 0x80: sz=1;
    case 0x81: case 0x83:
      d=X86ImmLen(sz);
      if (op==0x83) d=1;
      DecodeModRM(d);RmRmw(rg&7,Const(FetchImm(d)),sz);
      break;
    case 0xC6: sz=1;
    case 0xC7: //A qword takes a sign-extended dword.
      DecodeModRM(X86ImmLen(sz));WrRM(sz,Const(FetchImm(sz)));
      break;
    case 0xB0...0xB7: sz=1;
    case 0xB8...0xBF:
      if (sz==8) a=Const(FetchU64);
      else a=Const(FetchImm(sz));
      WrReg(op&7|rex_base,sz,a);
      break;
    case 0x8D: //LEA.
      DecodeModRM;
      if (!isMem) return FALSE;
      WrReg(rg,sz,ea);
      break;
    case 0x63: //MOVSXD. REX.W widens a dword; 66 selects a word.
      DecodeModRM;d=X86ImmLen(sz);
      a=RdRM(d);WrReg(rg,sz,SignExtTo64(a,d));
      break;
    case 0x69: case 0x6B: //IMUL r,r/m,imm.
      d=X86ImmLen(sz);
      if (op==0x6B) d=1;
      DecodeModRM(d);
      a=RdRM(sz);b=Const(FetchImm(d));
      WrReg(rg,sz,MulRes(a,b,sz,TRUE));
      break;
    case 0x1AF:
      DecodeModRM;a=RdReg(rg,sz);b=RdRM(sz);
      WrReg(rg,sz,MulRes(a,b,sz,TRUE));
      break;
    case 0xC0...0xC1: case 0xD0...0xD3: //Group 2 by imm8, one or CL.
      if (!(op&1)) sz=1;
      DecodeModRM(op<0xD0);
      if (op<0xD0) a=Const(FetchImm(1));
      else if (op&2) a=RdReg(1,1);
      else a=Const(1);
      DoShift(rg&7,a,sz);
      break;
    case 0xF6: sz=1;
    case 0xF7: //Only TEST has an immediate after the displacement.
      d=0;
      if (Peek>>3&7<=1) d=X86ImmLen(sz);
      DecodeModRM(d);r2=rg&7;
      if (r2==2 || r2==3)
	RmRmw(8+r2,0,sz);
      else if (lockf)
	AtomFault;
      else if (r2<=1) {
	a=RdRM(sz);b=Const(FetchImm(d));Arith(4,a,b,sz);
      } else if (r2>=6) {
	if (Div(sz,r2==7,&r,&h,start)) AxDx(r,h,sz);
      } else {
	a=RdRM(sz);b=RdReg(0,sz);r=MulRes(a,b,sz,r2==5,&h);AxDx(r,h,sz);
      }
      break;
    case 0xFE: sz=1;
    case 0xFF:
      DecodeModRM;d=rg&7;
      if (d<2) RmRmw(8+d,0,sz);
      else if (op==0xFE || d&1 || d==7) return FALSE;
      else if (lockf) AtomFault;
      else if (d==4) Jump(RdRM(8));
      else if (d==2) {
	StkChk(-8);a=RdRM(8);StkPush(Here,8);Jump(a);
      } else {
	StkChk(-stk);StkPush(RdRM(stk),stk);
      }
      break;
    case 0x50...0x5F: //PUSH and POP register, including RSP itself.
      d=op&7|rex_base;
      if (op&8) WrReg(d,stk,StkPop(stk));
      else StkPush(RdReg(d,stk),stk);
      break;
    case 0x68: case 0x6A:
      d=X86ImmLen(stk);
      if (op==0x6A) d=1;
      StkPush(Const(FetchImm(d)),stk);
      break;
    case 0x8F: //POP r/m addresses through the popped RSP.
      if (Peek>>3&7) {
	DecodeModRM;
	return FALSE;
      }
      a=StkPop(stk);DecodeModRM;WrRM(stk,a);
      break;
    case 0x99: WrReg(2,sz,SignOf(RdReg(0,sz),sz)); break; //CWD/CDQ/CQO.
    case 0x9C: StkPush(FlagsGet,8); break;
    case 0x9D: FlagsSet(StkPop(8)); break;
    case 0xF9: FlagBit(F_CF,TRUE); break; //STC, in Demo/Asm/AsmAndC3.
    case 0xFA...0xFB: FlagBit(F_IF,op&1); break; //CLI and STI.
    case 0xFC...0xFD: FlagBit(F_DF,op&1); break; //CLD and STD.
    case 0x90: if (rex_base) return FALSE; break;
    case 0x70...0x7F: Branch(op&15,FetchImm(1)); break;
    case 0x180...0x18F: Branch(op&15,FetchImm(4)); break;
    case 0xEB: JumpRel(FetchImm(1)); break;
    case 0xE9: JumpRel(FetchImm(4)); break;
    case 0xE8: d=FetchImm(4);StkPush(Here,8);JumpRel(d); break;
    case 0xC2: case 0xC3:
      d=0;
      if (op==0xC2) d=FetchImm(2)&0xFFFF;
      a=StkPop(8);RspAdd(d);Jump(a);
      break;
    case 0x190...0x19F: DecodeModRM;WrRM(1,Cond(op&15)); break;
    case 0x140...0x14F: //CMOVcc writes a dword destination even when false.
      DecodeModRM;a=RdRM(sz);b=RdReg(rg,sz);r=Cond(op&15);
      WrReg(rg,sz,Select(r,a,b));
      break;
    case 0x1B6: case 0x1B7: case 0x1BE: case 0x1BF: //MOVZX and MOVSX.
      DecodeModRM;d=op&1+1;a=RdRM(d);
      if (op&8) a=SignExtTo64(a,d);
      WrReg(rg,sz,a);
      break;
    case 0x1A3: case 0x1AB: case 0x1B3: case 0x1BB: //BT, BTS, BTR and BTC.
      DecodeModRM;DoBit(op>>3&3,RdReg(rg,sz),sz);
      break;
    case 0x1BA:
      DecodeModRM(1);DoBit(rg&7-4,Const(Fetch8&(sz*8-1)),sz);
      break;
    default: return FALSE;
  }
  return TRUE;
}
