I64 FCompare(F64 a,F64 b)
{//CF, PF and ZF encode less, equal and unordered for both x87 and SSE.
  U64 x=a(U64),y=b(U64),xm=x&0x7FFFFFFFFFFFFFFF,ym=y&0x7FFFFFFFFFFFFFFF;
  I64 flags=0;
  if (xm>0x7FF0000000000000 || ym>0x7FF0000000000000) flags=0x45;
  else if (x==y || !xm && !ym) flags=0x40;
  else if (a<b) flags=1;
  return flags;
}

U64 FIntBound(I64 size)
{//IEEE exponent of the signed destination's upper limit.
  return (1022+size*8)<<52;
}

I64 FIntBits(F64 value,F64 rounded,U64 bound,Bool trunc)
{//Invalid, precision and rounded-up indications for FIST and FISTTP.
  U64 bits=rounded(U64),mag=bits&0x7FFFFFFFFFFFFFFF,
	old=value(U64)&0x7FFFFFFFFFFFFFFF;
  I64 flags=0;
  if (mag>bound || mag==bound && !(bits>>63)) flags=1;
  else if (mag!=old) {
    flags=0x20;
    if (!trunc && mag>old) flags|=0x200;
  }
  return flags;
}

U64 fpu_const[7]={0x3FF0000000000000,0x400A934F0979A371,
      0x3FF71547652B82FE,0x400921FB54442D18,0x3FD34413509F79FF,
      0x3FE62E42FEFA39EF,0};

U64 FTestBits(U64 bits)
{//FTST sets C3, C2 and C0, treating either zero as equal.
  U64 mag=bits&0x7FFFFFFFFFFFFFFF;
  I64 flags=bits>>63<<8;
  if (mag>0x7FF0000000000000) flags=0x4500;
  else if (!mag) flags=0x4000;
  return flags;
}

#ifndef HEMU_JIT
F64 FIntRound(F64 value,I64 mode)
{//x87 rounding: nearest even, down, up or truncate.
  if (value(U64)&0x7FFFFFFFFFFFFFFF>=0x4330000000000000) return value;
  switch (mode) {
    case 0: return Round(value);
    case 1: return Floor(value);
    case 2: return Ceil(value);
  }
  return Trunc(value);
}

F64 FArith(I64 op,F64 arg1,F64 arg2)
{//The memory and ST0-destination opcode order.
  switch (op) {
    case 0:
      return arg1+arg2;
    case 1:
      return arg1*arg2;
    case 4:
      return arg1-arg2;
    case 5:
      return arg2-arg1;
    case 6:
      return arg1/arg2;
  }
  return arg2/arg1;
}
#endif
