U0 JitSign(CWasmBuf *f,I64 size)
{//WebAssembly orders its three sign extensions by log2 of the byte width.
  if (size<8) WasmByte(f,W_I64_EXTEND8_S+Bsf(size));
}

U0 JitMask(CWasmBuf *f,I64 size)
{
  if (size<8) WasmImmOp(f,W_I64_AND,1<<(size*8)-1);
}

U0 JitLocalValue(CWasmBuf *f,I64 local,I64 size,Bool is_signed=FALSE)
{
  WasmArg(f,W_LOCAL_GET,local);
  if (is_signed) JitSign(f,size);
  else JitMask(f,size);
}

U0 JitKeepBits(CWasmBuf *f,I64 addr,I64 mask)
{//Leave the word address and its preserved bits on the operand stack.
  WasmI32(f,addr);WasmWordRd(f,addr);
  WasmImmOp(f,W_I64_AND,~mask);
}

U0 JitResultFlags(CWasmBuf *f,I64 size)
{
  WasmI64(f,0xFFFFFFFFFFFFFFFF>>(64-size*8));WasmArg(f,W_LOCAL_SET,45);
  WasmI64(f,size*8-1);WasmArg(f,W_LOCAL_SET,46);
  WasmCopy(f,jit_expr_X86ZSP,jit_expr_X86ZSP_SIZE);WasmByte(f,W_I64_OR);
}

U0 JitFlags(CWasmBuf *f,I64 kind,I64 size,Bool keep_carry=FALSE,
      Bool with_carry=FALSE)
{
  JitKeepBits(f,jit_host.rfl,0x8D5-keep_carry);JitResultFlags(f,size);
  if (kind!=2) {
    if (with_carry) WasmArg(f,W_LOCAL_GET,6);
    else WasmI64(f,0);
    WasmArg(f,W_LOCAL_SET,47);
    if (kind==1) WasmCopy(f,jit_expr_X86SubBits,jit_expr_X86SubBits_SIZE);
    else WasmCopy(f,jit_expr_X86AddBits,jit_expr_X86AddBits_SIZE);
    if (keep_carry) WasmImmOp(f,W_I64_AND,-2);
    WasmByte(f,W_I64_OR);
  }
  WasmMem(f,W_I64_STORE);
}

U0 JitCond(CWasmBuf *f,I64 cc)
{
  WasmWordRd(f,jit_host.rfl);WasmArg(f,W_LOCAL_SET,45);
  WasmCase(f,jit_expr_X86EvenCond,jit_expr_X86EvenCond_off,cc>>1);
  WasmByte(f,W_I32_WRAP_I64);
  if (cc&1) WasmByte(f,W_I32_EQZ);
}

U0 JitMulFlags(CWasmBuf *g,I64 size,Bool is_signed)
{
  JitKeepBits(g,jit_host.rfl,0x801);
  WasmI64(g,0xFFFFFFFFFFFFFFFF>>(64-size*8));WasmArg(g,W_LOCAL_SET,45);
  WasmI64(g,is_signed<<(size*8-1));WasmArg(g,W_LOCAL_SET,46);
  WasmCopy(g,jit_expr_X86MulFlags,jit_expr_X86MulFlags_SIZE);
  WasmByte(g,W_I64_OR);WasmMem(g,W_I64_STORE);
}

U0 JitShiftFlags(CWasmBuf *g,I64 size,I64 op,I64 n,I64 mask)
{
  I64 bits=size*8;
  JitKeepBits(g,jit_host.rfl,mask);
  if (n>0) {WasmI64(g,n);WasmArg(g,W_LOCAL_SET,47);}
  WasmI64(g,bits);WasmArg(g,W_LOCAL_SET,46);
  WasmCase(g,jit_expr_X86ShiftCarry,jit_expr_X86ShiftCarry_off,op);
  WasmArg(g,W_LOCAL_TEE,1);WasmByte(g,W_I64_OR);
  if (mask&0x800) {
    WasmCase(g,jit_expr_X86ShiftOverflow,jit_expr_X86ShiftOverflow_off,op);
    WasmImmOp(g,W_I64_MUL,0x800);WasmByte(g,W_I64_OR);
  }
  if (mask&0xC4) JitResultFlags(g,size);
  WasmMem(g,W_I64_STORE);
}
