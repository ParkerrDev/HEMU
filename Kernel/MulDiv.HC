U64 MulRes(U64 arg1,U64 arg2,I64 size,Bool sign,U64 *_high=NULL)
{//Only CF and OF are defined; retain the other flags.
  U64 res,high,mask=SizeMask(size);
  arg1&=mask;arg2&=mask;
  if (size==8) {
    res=arg1*arg2;
    high=MulHigh(arg1,arg2,sign);
  } else {
    if (sign) res=SignExtTo64(arg1,size)*SignExtTo64(arg2,size);
    else res=arg1*arg2;
    high=res>>(size*8)&mask;
  }
  rfl=rfl&~(F_CF|F_OF)|X86MulFlags(res,high,sign<<(size*8-1),mask);
  if (_high) *_high=high;
  return res&mask;
}

U0 Grp3(I64 size,U64 fault_rip)
{//F6/F7 share TEST, unary arithmetic, full products and dividends.
  I64 op=rg&7;
  U64 arg,res,high,imm;
  if (op==2 || op==3) {
    RmRmw(8+op,0,size);
    return;
  }
  if (lockf) {
    AtomFault;
    return;
  }
  arg=RdRM(size);
  if (op<=1) {
    imm=FetchImm(size);
    Arith(4,arg,imm,size);
    return;
  }
  if (op<=5) res=MulRes(arg,RdReg(0,size),size,op==5,&high);
  else if (!X86Div(reg[2],reg[0],arg,size,op==7,&res,&high)) {
    ExceptDiv(fault_rip);
    return;
  }
  if (size==1) WrReg(0,2,res&255|high<<8);
  else {
    WrReg(0,size,res);WrReg(2,size,high);
  }
}
