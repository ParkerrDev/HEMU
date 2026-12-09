//The x87 stack uses F64 precision.
//80-bit memory operands are rejected; this is not an 80-bit x87 model.
//It has the forms V5.03 runs or its compiler emits, and no others.

#include "X86Float"

I64 F64ToInt(F64 value)
{//An invalid signed conversion returns integer indefinite.
  U64 bits=value(U64),mag=bits&0x7FFFFFFFFFFFFFFF;
  if (mag>0x43E0000000000000 ||
	mag==0x43E0000000000000 && !(bits>>63))
    return -I64_MAX-1;
  return ToI64(value);
}

U0 FPush(F64 value)
{
  fsp=(fsp-1)&7;
  fpr[fsp]=value;
}

U0 FpuPop()
{
  fsp=(fsp+1)&7;
}

#define FPU_ST0 fpr[fsp&7]
#define FPU_ST1 fpr[(fsp+1)&7]

U0 FIntStore(Bool trunc)
{//FISTP or FISTTP m64 with masked exception flags.
  I64 mode=x87_cw>>10&3,res,flags;
  F64 value=FPU_ST0,rounded;
  if (trunc) mode=3;
  rounded=FIntRound(value,mode);
  flags=FIntBits(value,rounded,FIntBound(8),trunc);
  x87_sw=x87_sw&~0x200|flags;
  if (flags&1) {
    if (!(x87_cw&1)) {
      x87_sw|=0x8080;
      return;
    }
    res=1<<63;
  } else res=rounded;
  WrMem(ea,8,res);
  FpuPop;
}

Bool FCmpFL(F64 arg1,F64 arg2)
{//FCOMI. An unmasked invalid exception preserves ZF/PF/CF and TOP.
  I64 cmp=FCompare(arg1,arg2);
  x87_sw&=~0x200;
  rfl&=~(F_OF|F_SF|F_AF);
  if (cmp&F_PF) {
    x87_sw|=1;
    if (!(x87_cw&1)) {
      x87_sw|=0x8080;
      return FALSE;
    }
  }
  rfl=rfl&~(F_ZF|F_PF|F_CF)|cmp;
  return TRUE;
}

U64 FSwGet()
{//The stack top is stored separately from the other status bits.
  return x87_sw&~0x3800|fsp<<11;
}

Bool FpuMem(I64 op,I64 sub)
{//m64 floats, m32 and m64 integers and the control word.
  I64 size=8;
  if (op==0xDB) size=4;
  switch (op<<4|sub) {
    case 0xDC0...0xDC1: case 0xDC4...0xDC7:
      FPU_ST0=FArith(sub,FPU_ST0,RdMem(ea,8)(F64));
      break;
    case 0xDD0: FPush(RdMem(ea,8)(F64)); break;
    case 0xDB0: case 0xDF5: //FILD.
      FPush(ToF64(SignExtTo64(RdMem(ea,size),size)));
      break;
    case 0xDD1: case 0xDF7: FIntStore(sub==1); break;
    case 0xDD2...0xDD3:
      WrMem(ea,8,FPU_ST0(U64));
      if (sub==3) FpuPop;
      break;
    case 0xD95: x87_cw=RdMem(ea,2); break;
    case 0xD97: WrMem(ea,2,x87_cw); break;
    default:
      return FALSE;
  }
  return TRUE;
}

Bool FpuD9(I64 byte)
{//Fixed x87 opcodes D9 E0 through D9 FF.
  F64 x=FPU_ST0,y;
  switch (byte) {
    case 0xE0: FPU_ST0=-x; break;
    case 0xE1: FPU_ST0=(x(U64)&0x7FFFFFFFFFFFFFFF)(F64); break;
    case 0xE4: x87_sw=x87_sw&~0x4700|FTestBits(x(U64)); break; //FTST.
    case 0xE8...0xEE: FPush(fpu_const[byte-0xE8](F64)); break;
    case 0xF0: FPU_ST0=Pow(2.0,x)-1.0; break; //F2XM1.
    case 0xF1: //FYL2X.
      y=FPU_ST1*Ln(x)*fpu_const[2](F64);
      FpuPop;FPU_ST0=y;
      break;
    case 0xF2: FPU_ST0=Tan(x);FPush(1.0); break;
    case 0xF3: y=Arg(x,FPU_ST1);FpuPop;FPU_ST0=y; break;
    case 0xF7: FpuPop; break; //FINCSTP.
    case 0xF8: //FPREM.
      y=FPU_ST1;
      FPU_ST0=x-ToF64(F64ToInt(x/y))*y;
      break;
    case 0xFA: FPU_ST0=Sqrt(x); break;
    case 0xFC: FPU_ST0=FIntRound(x,x87_cw>>10&3); break;
    case 0xFD: FPU_ST0=x*Pow(2.0,ToF64(F64ToInt(FPU_ST1))); break;
    case 0xFE: FPU_ST0=Sin(x); break;
    case 0xFF: FPU_ST0=Cos(x); break;
    default:
      return FALSE;
  }
  return TRUE;
}

Bool FpuReg(I64 op,I64 sub,I64 sti)
{//x87 register forms are selected by the escape and ModRM /digit.
  F64 *slot=&fpr[(fsp+sti)&7],x=FPU_ST0,y=*slot;
  switch (op<<4|sub) {
    case 0xD80...0xD81: case 0xD84...0xD87: FPU_ST0=FArith(sub,x,y); break;
    case 0xD90: FPush(y); break; //FLD ST(i).
    case 0xD94...0xD97: return FpuD9(0xC0|sub<<3|sti);
    case 0xDB6: case 0xDF6: //FCOMI and FCOMIP.
      if (FCmpFL(x,y) && op==0xDF) FpuPop;
      break;
    case 0xDE0...0xDE1: case 0xDE4...0xDE7: //Reversed pairs swap.
      *slot=FArith(sub^sub>>2,y,x);
      FpuPop;
      break;
    case 0xDD0: break; //FFREE, paired with FINCSTP.
    case 0xDB4:
      if (sti==3) {fsp=0;x87_cw=0x37F;x87_sw=0;} //FNINIT.
      else if (sti==2) x87_sw&=~0x80FF; //FNCLEX.
      else return FALSE;
      break;
    case 0xDF4:
      if (sti) return FALSE;
      reg[0].u16[0]=FSwGet;
      break;
    default: return FALSE;
  }
  return TRUE;
}

Bool OpX87(U64 op)
{
  DecodeModRM;
  if (isMem)
    return FpuMem(op,rg&7);
  return FpuReg(op,rg&7,rm&7);
}
