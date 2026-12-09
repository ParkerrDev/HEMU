#include "X86Wide"
#include "X86Math"

U0 SetZSP(U64 val,I64 size)
{
  rfl=rfl&~(F_ZF|F_SF|F_PF)|X86ZSP(val,SizeMask(size),size*8-1);
}

U64 Arith(I64 op,U64 arg1,U64 arg2,I64 size)
{//Commit the six arithmetic flags together. Logical operations clear AF.
  I64 sign_bit=size*8-1;
  U64 mask=SizeMask(size),carry=rfl&F_CF,res=X86AluValue(op,arg1,arg2,mask,carry),
        flags=X86ZSP(res,mask,sign_bit);
  if (op==0 || op==2)
    flags|=X86AddBits(arg1,arg2,res,mask,sign_bit,carry*(op==2));
  else if (op==3 || op==5 || op==7)
    flags|=X86SubBits(arg1,arg2,res,mask,sign_bit,carry*(op==3));
  rfl=rfl&~(F_CF|F_PF|F_AF|F_ZF|F_SF|F_OF)|flags;
  return res;
}

I64 Cond(I64 code)
{
  return X86EvenCond(code>>1,rfl)^(code&1);
}
