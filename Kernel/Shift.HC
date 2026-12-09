U0 DoShift(I64 op,I64 cnt,I64 size)
{//Group 2 shifts and rotates, including carry as the extra rotate bit.
  U64 mask=SizeMask(size),val=RdRM(size)&mask,res=val,carry=rfl&F_CF;
  I64 bits=size*8,n;
  if (size==8) cnt&=63;
  else cnt&=31;
  n=cnt;
  if (op<2) n%=bits;
  else if (op<4 && size<4) n%=bits+1;
  if (n) res=X86ShiftValue(op,val,n,bits,mask,carry);
  WrRM(size,res); //Even a zero count zero-extends a 32-bit register.
  if (cnt) {
    if (n || op<2) carry=X86ShiftCarry(op,val,res,n,bits);
    rfl=rfl&~F_CF|carry;
    if (op>=4) SetZSP(res,size);
    if (cnt==1)
      rfl=rfl&~F_OF|X86ShiftOverflow(op,val,res,bits,carry)<<11;
  }
}
