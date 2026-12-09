U0 JitFxReg(CWasmBuf *f,I64 addr,I64 offset,I64 size,Bool restore)
{
  if (restore) {
    WasmI32(f,addr);JitMemAddr(f);
    JitMemIO(f,jit_load,size,offset);
    WasmMem(f,W_I64_STORE);
  } else {
    JitMemAddr(f);WasmWordRd(f,addr);
    JitMemIO(f,jit_store,size,offset);
  }
}

U0 JitFRound(CWasmBuf *f,Bool trunc)
{
  WasmArg(f,W_LOCAL_SET,36);
  if (trunc) {WasmArg(f,W_LOCAL_GET,36);WasmByte(f,W_F64_TRUNC);}
  else {
    WasmWordRd(f,jit_host.cw);WasmImmOp(f,W_I64_SHR_U,10);WasmImmOp(f,W_I64_AND,3);
    WasmArg(f,W_LOCAL_SET,0);
    WasmCopy(f,jit_expr_FIntRound,jit_expr_FIntRound_SIZE);
  }
}

U0 JitFInt(CWasmBuf *f,I64 bits,Bool trunc)
{
  JitFRound(f,trunc);WasmArg(f,W_LOCAL_SET,5);
  WasmI64(f,FIntBound(bits/8));WasmArg(f,W_LOCAL_SET,45);
  WasmI64(f,trunc);WasmArg(f,W_LOCAL_SET,46);
  WasmCopy(f,jit_expr_FIntBits,jit_expr_FIntBits_SIZE);WasmArg(f,W_LOCAL_SET,47);
  JitKeepBits(f,jit_host.sw,0x200);WasmArg(f,W_LOCAL_GET,47);
  WasmByte(f,W_I64_OR);WasmMem(f,W_I64_STORE);
  WasmArg(f,W_LOCAL_GET,47);WasmImmOp(f,W_I64_EQ,1);WasmArg(f,W_IF,0x7E);
    WasmI64(f,1<<(bits-1));
  WasmByte(f,W_ELSE);
    WasmArg(f,W_LOCAL_GET,5);WasmByte(f,W_I64_TRUNC_F64_S);
  WasmByte(f,W_END);
}

U0 JitFMath(CWasmBuf *f,I64 sub,I64 index)
{
  JitFReg(f,index);WasmArg(f,W_LOCAL_SET,36);
  WasmCase(f,jit_expr_FArith,jit_expr_FArith_off,sub);JitFReg(f,index,TRUE);
}

U0 JitFOperand(CWasmBuf *f,Bool push_addr=TRUE)
{//Fetch and guard the memory operand only after its opcode has been accepted.
  CX86Operand m;
  JitModRm(&m,f);
  if (!m.known_ram) JitRamOperand(f);
  if (push_addr) JitMemAddr(f);
}

Bool JitFpuMem(CWasmBuf *f,I64 op,I64 sub)
{
  I64 size=8;
  if (op==0xDB) size=4;
  else if (op==0xDF && sub==1) size=2;
  switch (op<<4|sub) {
    case 0xD95: case 0xD97: //FLDCW, FNSTCW.
      if (!jit_host.cw) return FALSE;
      JitFOperand(f,FALSE);JitFxReg(f,jit_host.cw,0,2,sub==5);
      break;
    case 0xDB1: case 0xDB3: case 0xDD1: case 0xDF1: case 0xDF7:
      if (!jit_host.cw || !jit_host.sw) return FALSE;
      JitMaterialize(f);WasmWordRd(f,jit_host.cw);
      WasmImmOp(f,W_I64_AND,0x21);WasmImmOp(f,W_I64_NE,0x21);JitFaultExit(f);
      JitFOperand(f);JitFReg(f,0);JitFInt(f,size*8,sub==1);
      JitMemIO(f,jit_store,size);JitFInc(f,1);
      break;
    case 0xDD0: //FLD m64.
      JitFOperand(f);JitRam(f,W_F64_LOAD);JitFPush(f);
      break;
    case 0xDD2: case 0xDD3: //FST, FSTP.
      JitFOperand(f);JitFReg(f,0);JitRam(f,W_F64_STORE);
      if (sub==3) JitFInc(f,1);
      break;
    case 0xDF5: case 0xDB0: //FILD m64 or m32.
      JitFOperand(f);JitMemIO(f,jit_load,size);JitSign(f,size);
      WasmByte(f,W_F64_CONVERT_I64_S);JitFPush(f);
      break;
    case 0xDC0...0xDC1: case 0xDC4...0xDC7:
      JitFOperand(f);JitRam(f,W_F64_LOAD);WasmArg(f,W_LOCAL_SET,5);
      JitFMath(f,sub,0);
      break;
    default: return FALSE;
  }
  return TRUE;
}

Bool JitFpuOp(CWasmBuf *f)
{
  I64 op=jit_decode.op,byte=JitImm(1,FALSE)&255,sub=byte>>3&7,sti=byte&7;
  if (!jit_host.fpr) return FALSE;
  if (byte<0xC0) return JitFpuMem(f,op,sub);
  jit_decode.j++;
  if (op==0xD8 || op==0xDC || op==0xDE) {
    if (sub==2 || sub==3) return FALSE;
    if (op==0xD8) {JitFReg(f,sti);sti=0;}
    else {
      JitFReg(f,0);
      if (sub>=4) sub^=1;
    }
    WasmArg(f,W_LOCAL_SET,5);JitFMath(f,sub,sti);
    if (op==0xDE) JitFInc(f,1);
  } else if (op==0xD9 && sub==0) {
    JitFReg(f,sti);JitFPush(f);
  } else if (op==0xD9 && sub==1) {
    JitFReg(f,0);JitFReg(f,sti);
    JitFReg(f,0,TRUE);JitFReg(f,sti,TRUE);
  } else if (op==0xD9 && 0xE8<=byte<=0xEE) {
    WasmByte(f,W_F64_CONST);WasmCopy(f,&fpu_const[sti],8);JitFPush(f);
  } else if (op==0xD9 && byte==0xFC && jit_host.cw) {
    JitMaterialize(f);JitFReg(f,0);JitFRound(f,FALSE);JitFReg(f,0,TRUE);
  } else if (op==0xD9 && (byte==0xE0 || byte==0xE1 || byte==0xFA)) {
    JitFReg(f,0);
    if (byte==0xFA) WasmByte(f,W_F64_SQRT);
    else if (sti) WasmByte(f,W_F64_ABS);
    else WasmByte(f,W_F64_NEG);
    JitFReg(f,0,TRUE);
  } else if (op==0xD9 && byte==0xE4 && jit_host.sw) {
    JitFReg(f,0);WasmByte(f,W_I64_REINTERPRET_F64);WasmArg(f,W_LOCAL_SET,2);
    JitKeepBits(f,jit_host.sw,0x4700);
    WasmCopy(f,jit_expr_FTestBits,jit_expr_FTestBits_SIZE);
    WasmByte(f,W_I64_OR);WasmMem(f,W_I64_STORE);
  } else if (op==0xDF && byte==0xE0 && jit_host.sw) {
    JitFStatus(f);JitRegWr(f,0,2);
  } else if (op==0xD9 && (byte==0xF6 || byte==0xF7)) {
    if (sti==6) JitFInc(f,-1);
    else JitFInc(f,1);
  } else if (op==0xDD && (sub==2 || sub==3)) {
    JitFReg(f,0);JitFReg(f,sti,TRUE);
    if (sub==3) JitFInc(f,1);
  } else if ((op==0xDB || op==0xDF) && (sub==5 || sub==6) && jit_host.sw) {
    JitMaterialize(f);
    JitFReg(f,0);WasmArg(f,W_LOCAL_SET,5);
    JitFReg(f,sti);WasmArg(f,W_LOCAL_SET,36);
    WasmCopy(f,jit_expr_FCompare,jit_expr_FCompare_SIZE);
    WasmArg(f,W_LOCAL_TEE,0);WasmImmOp(f,W_I64_EQ,0x45);JitFaultExit(f);
    JitKeepBits(f,jit_host.sw,0x200);WasmMem(f,W_I64_STORE);
    JitKeepBits(f,jit_host.rfl,0x8D5);WasmArg(f,W_LOCAL_GET,0);
    WasmByte(f,W_I64_OR);WasmMem(f,W_I64_STORE);
    if (op==0xDF) JitFInc(f,1);
  } else return op==0xDD && !sub; //FFREE needs no tag in the F64 stack.
  return TRUE;
}
