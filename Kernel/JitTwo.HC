Bool JitTwoOp(CWasmBuf *f)
{
  CJitDecode *d=&jit_decode;
  CX86Operand m;
  I64 op=d->op,size=d->size,
	width,target,ext,which,bit,k;
  if (op==0x31 && jit_host.tsc) {
    WasmWordRd(f,jit_host.tsc);WasmArg(f,W_LOCAL_TEE,0);JitRegWr(f,0,4);
    WasmArg(f,W_LOCAL_GET,0);WasmImmOp(f,W_I64_SHR_U,32);JitRegWr(f,2,4);
  } else if (op==0xAF) {
    JitModRm(&m,f);
    JitRegRd(f,m.reg_num,size);WasmArg(f,W_LOCAL_SET,0);
    JitOperand(f,&m,size);WasmArg(f,W_LOCAL_SET,1);
    JitMulValue(f,size,TRUE);WasmArg(f,W_LOCAL_GET,2);
    JitRegWr(f,m.reg_num,size);
  } else if (0x40<=op<=0x4F) {
    JitMaterialize(f);JitModRm(&m,f);
    JitOperand(f,&m,size);JitRegRd(f,m.reg_num,size);
    JitCond(f,op&15);WasmByte(f,W_SELECT);
    JitRegWr(f,m.reg_num,size);
  } else if (0x90<=op<=0x9F) {
    JitMaterialize(f);JitModRm(&m,f);
    JitCond(f,op&15);WasmByte(f,W_I64_EXTEND_I32_U);
    JitOperand(f,&m,1,TRUE);
  } else if (op==0xB6 || op==0xB7 || op==0xBE || op==0xBF) {
    width=1;if (op&1) width=2;
    JitModRm(&m,f);
    JitOperand(f,&m,width);
    if (op&8) JitSign(f,width);
    else JitMask(f,width);
    JitRegWr(f,m.reg_num,size);
  } else if (0x80<=op<=0x8F) {
    target=JitImm(4);target+=d->j;
    JitBranch(f,op&15,target,d->j);
  } else if (op==0xBA || op&0xE7==0xA3) { //BT, BTS, BTR and BTC.
    JitModRm(&m);which=op>>3&3;
    if (op==0xBA) {
      which=m.reg_num&7-4;
      if (which<0) return FALSE;
      bit=JitImm(1)&(size*8-1);
    }
    JitMaterialize(f);width=size;
    if (m.is_mem) JitEa(f,&m,d->j);
    if (op==0xBA) WasmI64(f,bit);
    else JitRegRd(f,m.reg_num,size);
    if (m.is_mem) { //A register bit offset is signed.
      if (op!=0xBA) JitSign(f,size);
      WasmArg(f,W_LOCAL_TEE,1);WasmImmOp(f,W_I64_SHR_S,3);
      WasmArg(f,W_LOCAL_GET,3);WasmByte(f,W_I64_ADD);WasmArg(f,W_LOCAL_SET,3);
      WasmArg(f,W_LOCAL_GET,1);WasmImmOp(f,W_I64_AND,7);width=1;
    } else WasmImmOp(f,W_I64_AND,size*8-1);
    WasmArg(f,W_LOCAL_SET,1);
    JitOperand(f,&m,width);WasmArg(f,W_LOCAL_SET,0);
    JitKeepBits(f,jit_host.rfl,1);
    WasmArg(f,W_LOCAL_GET,0);WasmArg(f,W_LOCAL_GET,1);WasmByte(f,W_I64_SHR_U);
    WasmImmOp(f,W_I64_AND,1);WasmByte(f,W_I64_OR);
    WasmMem(f,W_I64_STORE);
    if (which) {
      WasmArg(f,W_LOCAL_GET,0);
      WasmI64(f,1);WasmArg(f,W_LOCAL_GET,1);WasmByte(f,W_I64_SHL);
      if (which==2) {WasmImmOp(f,W_I64_XOR,-1);WasmByte(f,W_I64_AND);}
      else if (which==1) WasmByte(f,W_I64_OR);
      else WasmByte(f,W_I64_XOR);
      JitOperand(f,&m,width,TRUE);
    }
  } else if (op==0x1F) {
    JitModRm(&m);
  } else if (op==0xAE && jit_host.cw && jit_host.sw && jit_host.fpr &&
	jit_host.xmm_lo && jit_host.xmm_hi) {
    JitModRm(&m);ext=m.reg_num&7;
    if (ext!=0 && ext!=1 || !m.is_mem) return FALSE;
    if (d->fcache && d->x87) {d->retry_fpr=TRUE;return FALSE;}
    d->fx=TRUE;JitEa(f,&m,d->j);JitRamOperand(f,512);
    JitFxReg(f,jit_host.cw,0,2,ext);JitFxReg(f,jit_host.sw,2,2,ext);
    if (!ext) {
      JitMemAddr(f);WasmI64(f,0x1F80);JitRam(f,W_I64_STORE32,24,2);
    }
    for (k=0;k<8;k++)
      JitFxReg(f,jit_host.fpr+k*8,32+k*16,8,ext);
    for (k=0;k<16;k++) {
      JitFxReg(f,jit_host.xmm_lo+k*8,160+k*16,8,ext);
      JitFxReg(f,jit_host.xmm_hi+k*8,168+k*16,8,ext);
    }
  } else if (op==0x30 && jit_host.fs && jit_host.gs) {
    JitMaterialize(f);JitRegRd(f,1,4);
    WasmImmOp(f,W_I64_SUB,0xC0000100);WasmArg(f,W_LOCAL_TEE,1);
    WasmImmOp(f,W_I64_GT_U,1);JitFaultExit(f);
    WasmI32(f,jit_host.gs);WasmI32(f,jit_host.fs);
    WasmArg(f,W_LOCAL_GET,1);WasmByte(f,W_I32_WRAP_I64);WasmByte(f,W_SELECT);
    JitRegRd(f,2,4);WasmImmOp(f,W_I64_SHL,32);
    JitRegRd(f,0,4);WasmByte(f,W_I64_OR);WasmMem(f,W_I64_STORE);
    WasmI64(f,d->j);d->term=TRUE;
  } else return FALSE;
  return TRUE;
}
