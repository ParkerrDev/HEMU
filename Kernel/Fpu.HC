//The x87 stack uses F64 precision.
//80-bit memory operands are rejected; this is not an 80-bit x87 model.

#include "X86Float"

I64 F64ToInt(F64 value)
{//An invalid signed conversion returns integer indefinite.
  U64 bits=value(U64),mag=bits&0x7FFFFFFFFFFFFFFF;
  if (mag>0x43E0000000000000 ||
	mag==0x43E0000000000000 && !(bits>>63))
    return -I64_MAX-1;
  return ToI64(value);
}

F64 F32ToF64(U64 bits)
{//Subnormal F32 inputs retain the legacy zero approximation.
  U64 sign=bits<<32&0x8000000000000000,exp=bits>>23&255;
  if (!exp) return sign(F64);
  if (exp==255) exp=2047;
  else exp+=1023-127;
  return (sign|exp<<52|(bits&0x7FFFFF)<<29)(F64);
}

U64 F64ToF32b(F64 value)
{//Legacy truncation to F32, including underflow to signed zero.
  U64 bits=value(U64),sign=bits>>32&0x80000000,
      exp=bits>>52&2047,frac=bits>>29&0x7FFFFF;
  if (exp==2047) return sign|0x7F800000|frac;
  if (exp<=1023-127) return sign;
  if (exp>=1023-127+255) return sign|0x7F800000;
  return sign|(exp-1023+127)<<23|frac;
}

U0 FPush(F64 value)
{
  fsp=(fsp-1)&7;
  fpr[fsp]=value;
}

U0 FpuPop(I64 cnt=1)
{
  fsp=(fsp+cnt)&7;
}

#define FPU_ST0 fpr[fsp&7]
#define FPU_ST1 fpr[(fsp+1)&7]

U0 FIntStore(I64 size,Bool trunc,Bool pop)
{//FIST(P)/FISTTP with the destination's range and masked exception flags.
  I64 mode=x87_cw>>10&3,res,flags;
  F64 value=FPU_ST0,rounded;
  if (trunc) mode=3;
  rounded=FIntRound(value,mode);
  flags=FIntBits(value,rounded,FIntBound(size),trunc);
  x87_sw=x87_sw&~0x200|flags;
  if (flags&1) {
    if (!(x87_cw&1)) {
      x87_sw|=0x8080;
      return;
    }
    res=1<<(size*8-1);
  } else res=rounded;
  WrMem(ea,size,res);
  if (pop)
    FpuPop;
}

U0 FCmpSW(F64 arg1,F64 arg2)
{//FCOM condition bits C3/C2/C0.
  x87_sw=x87_sw&~0x4500|FCompare(arg1,arg2)<<8;
}

Bool FCmpFL(F64 arg1,F64 arg2,Bool unordered=FALSE)
{//An unmasked invalid exception preserves ZF/PF/CF and TOP.
  U64 bits1=arg1(U64)&0x7FFFFFFFFFFFFFFF,bits2=arg2(U64)&0x7FFFFFFFFFFFFFFF;
  I64 cmp=FCompare(arg1,arg2);
  x87_sw&=~0x200;
  rfl&=~(F_OF|F_SF|F_AF);
  if (cmp&F_PF && (!unordered ||
	0x7FF0000000000000<bits1<0x7FF8000000000000 ||
	0x7FF0000000000000<bits2<0x7FF8000000000000)) {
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

U0 FpuStArith(I64 sub,F64 arg)
{//Arithmetic and comparisons with ST0 as the destination.
  if (sub==2 || sub==3) {
    FCmpSW(FPU_ST0,arg);
    if (sub==3) FpuPop;
  } else
    FPU_ST0=FArith(sub,FPU_ST0,arg);
}

Bool FpuMem(I64 op,I64 sub)
{
  I64 i,value,digit,size=4;
  Bool neg;
  F64 arg;
  if (op&4) size=2;
  if (!(op&1) || !sub) { //All four arithmetic groups and FLD/FILD share the memory operand.
    if (op&2) arg=SignExtTo64(RdMem(ea,size),size);
    else if (op&4) arg=RdMem(ea,8)(F64);
    else arg=F32ToF64(RdMem(ea,4));
    if (op&1) FPush(arg);
    else FpuStArith(sub,arg);
    return TRUE;
  }
  switch (op<<4|sub) {
    case 0xDF5: FPush(ToF64(RdMem(ea,8)(I64))); break;
    case 0xDB1...0xDB3: case 0xDF1...0xDF3:
      FIntStore(size,sub==1,sub!=2);
      break;
    case 0xDD1: case 0xDF7: FIntStore(8,sub==1,TRUE); break;
    case 0xD92...0xD93: case 0xDD2...0xDD3:
      if (op==0xD9) WrMem(ea,4,F64ToF32b(FPU_ST0));
      else WrMem(ea,8,FPU_ST0(U64));
      if (sub==3) FpuPop;
      break;
    case 0xD95: x87_cw=RdMem(ea,2); break;
    case 0xD97: WrMem(ea,2,x87_cw); break;
    case 0xDD7: WrMem(ea,2,FSwGet); break;
    case 0xDF4: //FBLD: 18 decimal digits and a sign byte.
      value=0;
      for (i=8;i>=0;i--) {
	digit=RdMem(ea+i,1);
	value=value*100+digit>>4*10+digit&15;
      }
      if (RdMem(ea+9,1)&0x80) value=-value;
      FPush(ToF64(value));
      break;
    case 0xDF6: //FBSTP.
      value=F64ToInt(FIntRound(FPU_ST0,x87_cw>>10&3));
      neg=value<0;
      if (neg) value=-value;
      for (i=0;i<9;i++) {
	WrMem(ea+i,1,value%10|(value/10%10)<<4);
	value/=100;
      }
      WrMem(ea+9,1,neg<<7);
      FpuPop;
      break;
    default:
      return FALSE;
  }
  return TRUE;
}

Bool FpuD9(I64 byte)
{//Fixed x87 opcodes D9 D0 through D9 FF.
  I64 exp;
  F64 x=FPU_ST0,y,log2e=0x3FF71547652B82FE(F64);
  switch (byte) {
    case 0xD0: break; //FNOP.
    case 0xE0: FPU_ST0=-x; break;
    case 0xE1: FPU_ST0=(x(U64)&0x7FFFFFFFFFFFFFFF)(F64); break;
    case 0xE4: x87_sw=x87_sw&~0x4700|FTestBits(x(U64)); break; //FTST.
    case 0xE8...0xEE: FPush(fpu_const[byte-0xE8](F64)); break;
    case 0xF0: FPU_ST0=Pow(2.0,x)-1.0; break; //F2XM1.
    case 0xF1: case 0xF9: //FYL2X, FYL2XP1.
      if (byte==0xF9) x+=1.0;
      y=FPU_ST1*Ln(x)*log2e;
      FpuPop;FPU_ST0=y;
      break;
    case 0xF2: FPU_ST0=Tan(x);FPush(1.0); break;
    case 0xF3: y=Arg(x,FPU_ST1);FpuPop;FPU_ST0=y; break;
    case 0xF4: //FXTRACT.
      if (!(x(U64)&0x7FFFFFFFFFFFFFFF)) {
	FPU_ST0=0.0;FPush(0.0);
      } else {
	y=Ln(Abs(x))*log2e;
	exp=F64ToInt(y);
	if (ToF64(exp)>y) exp--;
	FPU_ST0=ToF64(exp);FPush(x/Pow(2.0,ToF64(exp)));
      }
      break;
    case 0xF6: fsp=(fsp-1)&7; break;
    case 0xF7: fsp=(fsp+1)&7; break;
    case 0xF8: //FPREM.
      y=FPU_ST1;
      FPU_ST0=x-ToF64(F64ToInt(x/y))*y;
      break;
    case 0xFA: FPU_ST0=Sqrt(x); break;
    case 0xFB: FPU_ST0=Sin(x);FPush(Cos(x)); break;
    case 0xFC: FPU_ST0=FIntRound(x,x87_cw>>10&3); break;
    case 0xFD: FPU_ST0=x*Pow(2.0,ToF64(F64ToInt(FPU_ST1))); break;
    case 0xFE: FPU_ST0=Sin(x); break;
    case 0xFF: FPU_ST0=Cos(x); break;
    default:
      return FALSE;
  }
  return TRUE;
}

U8 fpu_cc[4]={F_CF,F_ZF,F_CF|F_ZF,F_PF};

Bool FpuReg(I64 op,I64 sub,I64 sti)
{//x87 register forms are selected by the escape and ModRM /digit.
  F64 *slot=&fpr[(fsp+sti)&7],x=FPU_ST0,y=*slot;
  switch (op<<4|sub) {
    case 0xD80...0xD87: FpuStArith(sub,y); break;
    case 0xD90: FPush(y); break; //FLD ST(i).
    case 0xD91: FPU_ST0=y;*slot=x; break; //FXCH.
    case 0xD92...0xD97: return FpuD9(0xC0|sub<<3|sti);
    case 0xDA0...0xDA3: case 0xDB0...0xDB3: //FCMOVcc.
      if (rfl&fpu_cc[sub]!=0 ^^ op==0xDB) FPU_ST0=y;
      break;
    case 0xDB5...0xDB6: case 0xDF5...0xDF6:
      if (FCmpFL(x,y,sub==5) && op==0xDF) FpuPop;
      break;
    case 0xDC0...0xDC1: case 0xDC4...0xDC7:
    case 0xDE0...0xDE1: case 0xDE4...0xDE7:
      if (sub>=4) sub^=1;
      *slot=FArith(sub,y,x);
      if (op==0xDE) FpuPop;
      break;
    case 0xDA5: case 0xDE3: //FUCOMPP/FCOMPP.
      if (sti!=1) return FALSE;
      FCmpSW(x,y);FpuPop(2);
      break;
    case 0xDD0: break; //FFREE, paired with FINCSTP.
    case 0xDD2...0xDD5:
      if (sub<4) *slot=x;
      else FCmpSW(x,y);
      if (sub&1) FpuPop;
      break;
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
