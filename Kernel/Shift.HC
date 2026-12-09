U0 DoShift(I64 op,I64 cnt,I64 size)
{//Group 2 shifts and rotates, including carry as the extra rotate bit.
  U64 mask=SizeMask(size),val=RdRM(size)&mask,res=val,carry=rfl&F_CF;
  I64 bits=size*8,n;
  n=cnt&=63>>(size<8);
  if (op<2) n%=bits;
  else if (op<4 && size<4) n%=bits+1;
  if (n) res=X86ShiftValue(op,val,n,bits,mask,carry);
  WrRM(size,res); //Even a zero count zero-extends a 32-bit register.
  if (cnt && (n || op<2)) { //OF is undefined past one bit: use its rule.
    carry=X86ShiftCarry(op,val,res,n,bits);
    rfl=rfl&~(F_CF|F_OF)|carry|X86ShiftOverflow(op,val,res,bits,carry)<<11;
    if (op>=4) rfl=rfl&~(F_ZF|F_SF|F_PF)|X86ZSP(res,mask,bits-1);
  }
}
