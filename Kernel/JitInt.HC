U0 JitAluValue(CWasmBuf *f,I64 grp,I64 size,I64 save=W_LOCAL_SET)
{//Operands are locals 0 and 1; the result goes to local 2.
  if (grp==2 || grp==3) {
    WasmWordRd(f,jit_host.rfl);WasmImmOp(f,W_I64_AND,1);
    WasmArg(f,W_LOCAL_SET,6);
    WasmI64(f,0xFFFFFFFFFFFFFFFF>>(64-size*8));WasmArg(f,W_LOCAL_SET,45);
  }
  WasmCase(f,jit_expr_X86AluValue,jit_expr_X86AluValue_off,grp);
  WasmArg(f,save,2);
}

//Flag recipes for ADD, OR, ADC, SBB, AND, SUB, XOR and CMP.
U8 jit_alu_flags[8]={0,2,0,1,2,1,2,1};

U0 JitMulValue(CWasmBuf *f,I64 size,Bool is_signed)
{//Low product in local 2 and upper operand-sized half in local 1.
  I64 i;
  for (i=0;i<2;i++) {
    WasmArg(f,W_LOCAL_GET,i);
    if (is_signed && size<8) JitSign(f,size);
  }
  WasmByte(f,W_I64_MUL);WasmArg(f,W_LOCAL_SET,2);
  if (size==8) {
    WasmI64(f,is_signed);WasmArg(f,W_LOCAL_SET,47);
    WasmCopy(f,jit_expr_MulHigh,jit_expr_MulHigh_SIZE);
  } else {
    WasmArg(f,W_LOCAL_GET,2);WasmImmOp(f,W_I64_SHR_U,size*8);JitMask(f,size);
  }
  WasmArg(f,W_LOCAL_SET,1);
  JitDefer(f,JIT_MUL,size,0x801,is_signed);
}

U0 JitAdvance(CWasmBuf *f,I64 reg_num)
{
  JitRegRd(f,reg_num,8);WasmArg(f,W_LOCAL_GET,6);
  WasmByte(f,W_I64_ADD);JitRegWr(f,reg_num,8);
}

U0 JitStringBody(CWasmBuf *f,I64 op,I64 size,Bool eager)
{
  CX86Operand mem;
  Bool src,compare;
  op&=~1;
  src=op==0xA4 || op==0xA6 || op==0xAC;
  compare=op==0xA6 || op==0xAE;
  mem.is_mem=TRUE;mem.known_ram=FALSE;
  if (src) {
    JitRegRd(f,6,8);WasmArg(f,W_LOCAL_SET,3);
    JitOperand(f,&mem,size);
  } else JitRegRd(f,0,size);
  if (op==0xAC) JitRegWr(f,0,size);
  else {
    if (compare) WasmArg(f,W_LOCAL_SET,0);
    JitRegRd(f,7,8);WasmArg(f,W_LOCAL_SET,3);
    if (compare) {
      JitOperand(f,&mem,size);WasmArg(f,W_LOCAL_SET,1);
      JitAluValue(f,5,size);
      if (eager) JitFlags(f,1,size);
      else JitDefer(f,1,size);
    } else JitOperand(f,&mem,size,TRUE);
  }
  if (src) JitAdvance(f,6);
  if (op!=0xAC) JitAdvance(f,7);
}

U0 JitShift(CWasmBuf *f,CX86Operand *m,I64 size,I64 op,I64 cnt)
{//A count of -1 is CL's, masked in local 47. Only a nonzero one sets flags.
  I64 bits=size*8,n=cnt,mask=0x801;
  Bool through=op==2 || op==3;
  if (op<2) n%=bits;
  else if (through && size<4) n%=bits+1;
  if (through && n) JitMaterialize(f);
  JitOperand(f,m,size);WasmArg(f,W_LOCAL_SET,0);
  if (n) {
    if (through) {
      WasmWordRd(f,jit_host.rfl);WasmImmOp(f,W_I64_AND,1);
      WasmArg(f,W_LOCAL_SET,1);
    }
    if (n>0) {WasmI64(f,n);WasmArg(f,W_LOCAL_SET,47);}
    WasmI64(f,bits);WasmArg(f,W_LOCAL_SET,46);
    WasmI64(f,0xFFFFFFFFFFFFFFFF>>(64-bits));WasmArg(f,W_LOCAL_SET,45);
    WasmCase(f,jit_expr_X86ShiftValue,jit_expr_X86ShiftValue_off,op);
  } else WasmArg(f,W_LOCAL_GET,0);
  WasmArg(f,W_LOCAL_TEE,2);JitOperand(f,m,size,TRUE);
  if (!cnt || through && !n) return;
  if (op>=4) mask|=0xC4;
  if (cnt>0) JitDefer(f,JIT_SHIFT,size,mask,op,n);
  else {
    WasmArg(f,W_LOCAL_GET,47);WasmByte(f,W_I32_WRAP_I64);WasmArg(f,W_IF,0x40);
    JitShiftFlags(f,size,op,-1,mask);WasmByte(f,W_END);
  }
}

U0 JitPushAddr(CWasmBuf *f,I64 size)
{//The stack range has been checked before any source MMIO read.
  JitRspAdd(f,-size);JitSpAddr(f);
}

U0 JitPush(CWasmBuf *f,I64 size)
{
  WasmArg(f,W_LOCAL_SET,JIT_VALUE);JitPushAddr(f,size);
  WasmArg(f,W_LOCAL_GET,JIT_VALUE);JitMemIO(f,jit_store,size);
}

U0 JitPop(CWasmBuf *f,I64 size,I64 extra=0)
{//Leave the old top on the operand stack while updating RSP.
  JitSpAddr(f);JitMemIO(f,jit_load,size);JitRspAdd(f,size+extra);
}

I64 JitSysOp(CWasmBuf *f)
{//Strings, IRET, RDTSC, WRMSR and FXSAVE. -1 leaves the opcode to X86Step.
  CJitDecode *d=&jit_decode;
  I64 op=d->two<<8|d->op,size=d->size,k;
  Bool compare;
  if (!(op&1)) size=1;
  if (0xA4<=op<=0xA7 || 0xAA<=op<=0xAF) {
    WasmI64(f,size);WasmI64(f,-size);WasmI32(f,jit_host.rfl);
    WasmMem(f,W_I32_LOAD,0,2);WasmI32(f,0x400);
    WasmByte(f,W_I32_AND);WasmByte(f,W_I32_EQZ);WasmByte(f,W_SELECT);
    WasmArg(f,W_LOCAL_SET,6);
    if (!d->rep) JitStringBody(f,op,size,FALSE);
    else {
      compare=op==0xA6 || op==0xA7 || op==0xAE || op==0xAF;
      JitMaterialize(f);WasmArg(f,W_BLOCK,0x40);WasmArg(f,W_LOOP,0x40);
      JitRegRd(f,1,8);WasmByte(f,W_I64_EQZ);WasmArg(f,W_BR_IF,1);
      JitStringBody(f,op,size,TRUE);
      JitRegRd(f,1,8);WasmImmOp(f,W_I64_SUB,1);
      JitRegWr(f,1,8);
      if (compare) {
	JitCond(f,4+(d->rep==2));
	WasmByte(f,W_I32_EQZ);WasmArg(f,W_BR_IF,1);
      }
      WasmArg(f,W_BR,0);WasmByte(f,W_END);WasmByte(f,W_END);
      WasmI64(f,d->j);d->term=TRUE;
    }
  } else if (op==0xC9) { //LEAVE checks RBP before RSP changes.
    k=8;
    if (size==2) k=2;
    JitStackOperand(f,0,5);JitRegRd(f,5,8);JitRegWr(f,4,8);
    JitPop(f,k);JitRegWr(f,5,k);
  } else if (op==0xCF) {
    JitStackOperand(f,0,4,40);jit_flag_cnt=0;
    WasmI32(f,jit_host.rfl);JitSpAddr(f);JitRam(f,W_I64_LOAD,16);
    WasmMem(f,W_I64_STORE);
    JitSpAddr(f);JitRam(f,W_I64_LOAD);
    JitSpAddr(f);JitRam(f,W_I64_LOAD,24);JitRegWr(f,4,8);
    d->if_break=d->term=TRUE;
  } else if (op==0x131) {
    if (!jit_host.tsc) return 0;
    WasmWordRd(f,jit_host.tsc);WasmArg(f,W_LOCAL_TEE,0);JitRegWr(f,0,4);
    WasmArg(f,W_LOCAL_GET,0);WasmImmOp(f,W_I64_SHR_U,32);JitRegWr(f,2,4);
  } else if (op==0x1AE) {
    if (!jit_host.cw || !jit_host.sw || !jit_host.fpr || !jit_host.xmm_lo ||
	  !jit_host.xmm_hi) return 0;
    JitModRm(&jit_m);k=jit_m.reg_num&7;
    if (k>1 || !jit_m.is_mem) return 0;
    if (d->fcache && d->x87) {d->retry_fpr=TRUE;return 0;}
    d->fx=TRUE;JitEa(f,&jit_m,d->j);JitRamOperand(f,512);
    JitFxReg(f,jit_host.cw,0,2,k);JitFxReg(f,jit_host.sw,2,2,k);
    if (!k) {
      JitMemAddr(f);WasmI64(f,0x1F80);JitRam(f,W_I64_STORE32,24,2);
    }
    for (op=0;op<8;op++)
      JitFxReg(f,jit_host.fpr+op*8,32+op*16,8,k);
    for (op=0;op<16;op++) {
      JitFxReg(f,jit_host.xmm_lo+op*8,160+op*16,8,k);
      JitFxReg(f,jit_host.xmm_hi+op*8,168+op*16,8,k);
    }
  } else if (op==0x130) {
    if (!jit_host.fs || !jit_host.gs) return 0;
    JitMaterialize(f);JitRegRd(f,1,4);
    WasmImmOp(f,W_I64_SUB,0xC0000100);WasmArg(f,W_LOCAL_TEE,1);
    WasmImmOp(f,W_I64_GT_U,1);JitFaultExit(f);
    WasmI32(f,jit_host.gs);WasmI32(f,jit_host.fs);
    WasmArg(f,W_LOCAL_GET,1);WasmByte(f,W_I32_WRAP_I64);WasmByte(f,W_SELECT);
    JitRegRd(f,2,4);WasmImmOp(f,W_I64_SHL,32);
    JitRegRd(f,0,4);WasmByte(f,W_I64_OR);WasmMem(f,W_I64_STORE);
    WasmI64(f,d->j);d->term=TRUE;
  } else return -1;
  return 1;
}
