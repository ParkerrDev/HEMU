U64 MulHigh(U64 arg1,U64 arg2,I64 sign)
{//Upper word of a 64 by 64 product.
  U64 lo1=arg1&0xFFFFFFFF,hi1=arg1>>32,
	lo2=arg2&0xFFFFFFFF,hi2=arg2>>32,
	lo=lo1*lo2,mid1=lo1*hi2,mid2=hi1*lo2,carry=lo>>32;
  carry+=mid1&0xFFFFFFFF;
  carry+=mid2&0xFFFFFFFF;
  U64 high=hi1*hi2+mid1>>32+mid2>>32+carry>>32;
  if (sign) {
    if (arg1>>63) high-=arg2;
    if (arg2>>63) high-=arg1;
  }
  return high;
}

U64 X86MulFlags(U64 low,U64 high,U64 sign_bit,U64 mask)
{//IMUL fits if the high half extends the sign of the low half.
  U64 expected=0;
  if (low&sign_bit) expected=mask;
  return (high!=expected)*0x801;
}

U64 X86ZSP(U64 value,U64 mask,I64 sign_bit)
{//Zero, sign and even parity. The parity table is indexed by a folded byte.
  U64 val=value&mask,parity=val^val>>4;
  return (!val)<<6|(val>>sign_bit&1)<<7|(0x9669>>(parity&15)&1)<<2;
}

U64 X86AddBits(U64 arg1,U64 arg2,U64 res,U64 mask,I64 sign_bit,U64 carry)
{//CF, OF and AF for ADD and ADC, including a carry through every bit.
  U64 left=arg1&mask,low=res&mask,overflow=(arg1^res)&(arg2^res);
  return (low<left)|((low==left)&carry)|(overflow>>sign_bit&1)<<11|
	(arg1^arg2^res)&16;
}

U64 X86SubBits(U64 arg1,U64 arg2,U64 res,U64 mask,I64 sign_bit,U64 carry)
{
  U64 left=arg1&mask,right=arg2&mask,overflow=(arg1^arg2)&(arg1^res);
  return (left<right)|((left==right)&carry)|(overflow>>sign_bit&1)<<11|
	(arg1^arg2^res)&16;
}

U64 X86ShiftValue(I64 op,U64 val,I64 n,I64 bits,U64 mask,U64 carry)
{//Group 2 result after count normalization. Carry rotates require n>0.
  switch (op) {
    case 0: return (val<<n|val>>(bits-n))&mask;
    case 1: return (val>>n|val<<(bits-n))&mask;
    case 2: return (val<<n|carry<<(n-1))&mask|(val>>(bits+1-n))*(n>1);
    case 3: return val>>n|carry<<(bits-n)|(val<<(bits+1-n)&mask)*(n>1);
    case 4: case 6: return val<<n&mask;
    case 5: return val>>n;
    case 7: return (val<<(64-bits))(I64)>>(64-bits)>>n&mask;
  }
  return val;
}

U64 X86ShiftCarry(I64 op,U64 val,U64 res,I64 n,I64 bits)
{
  switch (op) {
    case 0: return res&1;
    case 1: return res>>(bits-1)&1;
    case 2: case 4: case 6: return val>>(bits-n)&1;
    case 3: case 5: return val>>(n-1)&1;
    case 7: return (val<<(64-bits))(I64)>>(64-bits)>>(n-1)&1;
  }
  return 0;
}

U64 X86ShiftOverflow(I64 op,U64 val,U64 res,I64 bits,U64 carry)
{//Architecturally defined for a one-bit shift or rotate.
  switch (op) {
    case 0: case 2: case 4: case 6: return (res>>(bits-1)^carry)&1;
    case 1: case 3: return (res>>(bits-1)^res>>(bits-2))&1;
    case 5: return val>>(bits-1)&1;
    case 7: return 0;
  }
  return 0;
}

U64 X86EvenCond(I64 pair,U64 flags)
{//Each pair of x86 conditions tests a predicate and its inverse.
  switch (pair) {
    case 0: return flags>>11&1;                        //Overflow.
    case 1: return flags&1;                            //Below.
    case 2: return flags>>6&1;                         //Equal.
    case 3: return flags&0x41!=0;                      //Below or equal.
    case 4: return flags>>7&1;                         //Sign.
    case 5: return flags>>2&1;                         //Parity.
    case 6: return (flags>>7^flags>>11)&1;             //Less.
    case 7: return (flags>>6|(flags>>7^flags>>11))&1;    //Less or equal.
  }
  return 0;
}

U64 X86AluValue(I64 op,U64 arg1,U64 arg2,U64 mask,U64 carry)
{
  switch (op) {
    case 0: return arg1+arg2;
    case 1: return arg1|arg2;
    case 2: return (arg1+arg2+carry)&mask;
    case 3: return (arg1-arg2-carry)&mask;
    case 4: return arg1&arg2;
    case 5: case 7: return arg1-arg2;
    case 6: return arg1^arg2;
  }
  return 0;
}

I64 X86Div(U64 dx,U64 ax,U64 operand,I64 size,I64 sign,U64 *_quot,U64 *_rem)
{//Divide a double-width dividend without committing a faulting result.
  I64 bits=size*8,shift=64-bits,neg_quot=0;
  U64 mask=0xFFFFFFFFFFFFFFFF>>shift,high=dx&mask,low=ax,
      divisor=operand&mask,limit=mask,quot;
  if (size==1) high=ax>>8&255;
  if (size<8) {low=high<<bits|ax&mask;high=0;}
  if (sign && (size<8 || high==low(I64)>>63)) {
    if (size<8) low=(low<<(64-2*bits))(I64)>>(64-2*bits);
    divisor=(divisor<<shift)(I64)>>shift;
    if (!divisor) return 0;
    if (size>=4 && ((low==1(U64)<<63)&(divisor==-1))) return 0;
    quot=low(I64)/divisor(I64);
    if ((quot+(1(U64)<<(bits-1)))&~mask) return 0;
  } else {
    if (sign) { //A signed dividend wider than one host word.
      neg_quot=(high^divisor)>>63;
      if (high>>63) {low=-low;high=~high+!low;}
      if (divisor>>63) divisor=-divisor;
      limit=(1(U64)<<63)-!neg_quot;
    }
    if (high>=divisor) return 0;
    if (size<8 || !high) quot=low/divisor;
    else quot=X86DivHigh(high,low,divisor);
    if (quot>limit) return 0;
    if (neg_quot) quot=-quot;
  }
  *_quot=quot;
  *_rem=(ax-quot*operand)&mask; //Remainder modulo the destination width.
  return 1;
}
