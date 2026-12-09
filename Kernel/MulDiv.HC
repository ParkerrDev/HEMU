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

Bool Div(I64 size,Bool sign,U64 *_quot,U64 *_rem,U64 start)
{//DX:AX by r/m. A quotient that does not fit faults at the instruction.
  if (X86Div(reg[2],reg[0],RdRM(size),size,sign,_quot,_rem)) return TRUE;
  ExceptDiv(start);
  return FALSE;
}

U0 AxDx(U64 lo,U64 hi,I64 size)
{//A product or quotient and its high half or remainder. Bytes use AL, AH.
  if (size==1) WrReg(0,2,lo&255|hi<<8);
  else {
    WrReg(0,size,lo);WrReg(2,size,hi);
  }
}
