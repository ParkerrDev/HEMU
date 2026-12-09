U0 JitAluValue(CWasmBuf *f,I64 grp,I64 size,I64 save=W_LOCAL_SET)
{//Operands are locals 0 and 1; the result goes to local 2.
  if (grp==2 || grp==3) {
    WasmWordRd(f,jit_host.rfl);WasmImmOp(f,W_I64_AND,1);WasmArg(f,W_LOCAL_SET,6);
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
      WasmWordRd(f,jit_host.rfl);WasmImmOp(f,W_I64_AND,1);WasmArg(f,W_LOCAL_SET,1);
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

Bool JitIntOp(CWasmBuf *f)
{
  CJitDecode *d=&jit_decode;
  CX86Operand m;
  I64 op=d->op,szv=d->size,lo=op&7,grp=op>>3,reg_num=lo|d->rex<<3&8,
    size=1,stack_size=8,width,value,ext,target,cnt;
  Bool dst_rm,compare,immediate;
  if (op==0xF6 || op==0xF7) {
    JitModRm(&m);ext=m.reg_num&7;
  }
  if (op&1) size=szv;
  if (szv==2) stack_size=2;
  if (0x88<=op<=0x8B) {
    JitModRm(&m,f);
    JitOperand(f,&m,size,FALSE,!(op&2));
    JitOperand(f,&m,size,TRUE,op&2);
  } else if (op==0xD7) {
    m.is_mem=TRUE;m.disp=0;m.base=3;m.index=-1;m.shift=0;
    m.rip_rel=FALSE;m.known_ram=FALSE;
    JitEa(f,&m,d->j);WasmArg(f,W_LOCAL_GET,3);
    JitRegRd(f,0,1);WasmByte(f,W_I64_ADD);WasmArg(f,W_LOCAL_SET,3);
    JitOperand(f,&m,1);JitRegWr(f,0,1);
  } else if (op==0xC6 || op==0xC7) {
    width=X86ImmLen(size);JitModRm(&m,f,width);
    WasmI64(f,JitImm(width));JitOperand(f,&m,size,TRUE);
  } else if (0xB0<=op<=0xBF) {
    size=szv;if (op<0xB8) size=1;
    WasmI64(f,JitImm(size));JitRegWr(f,reg_num,size);
  } else if (op<0x40 && lo<=5 || 0x80<=op<=0x85 && op!=0x82 ||
	op==0xA8 || op==0xA9 || (op==0xF6 || op==0xF7) && ext<=1) {
    immediate=op<0x40 && lo>=4 || 0x80<=op<=0x83 || op>=0xA8;
    dst_rm=op>=0x40 || lo>=4 || !(op&2);
    compare=op==0x84 || op==0x85 || op>=0xA8; //TEST never writes a result.
    if (compare) grp=4;
    if (op<0x40 && lo>=4 || op==0xA8 || op==0xA9) {
      m.is_mem=FALSE;m.r_m=0; //Immediate with accumulator.
    } else if (op<0xF6) JitModRm(&m);
    if (!compare && op>=0x80) grp=m.reg_num&7;
    if (!d->n) d->compare_head=compare || grp==7;
    if (immediate) {
      width=X86ImmLen(size);if (op==0x83) width=1;
      value=JitImm(width);
      if (op>=0xF6 && width==2) value&=0xFFFF;
    }
    if (m.is_mem) JitEa(f,&m,d->j);
    if (grp==2 || grp==3) JitMaterialize(f);
    JitOperand(f,&m,size,FALSE,!dst_rm);
    WasmArg(f,W_LOCAL_SET,0);
    if (immediate) WasmI64(f,value);
    else JitOperand(f,&m,size,FALSE,dst_rm);
    WasmArg(f,W_LOCAL_SET,1);JitAluValue(f,grp,size);
    if (grp!=7 && !compare) {
      WasmArg(f,W_LOCAL_GET,2);
      JitOperand(f,&m,size,TRUE,!dst_rm);
    }
    if (grp==2 || grp==3) JitFlags(f,jit_alu_flags[grp],size,FALSE,TRUE);
    else JitDefer(f,jit_alu_flags[grp],size);
  } else if (op==0x8D) {
    JitModRm(&m);
    if (!m.is_mem) return FALSE;
    JitEa(f,&m,d->j);WasmArg(f,W_LOCAL_GET,3);
    JitRegWr(f,m.reg_num,szv);
  } else if (op==0xFE || op==0xFF) {
    JitModRm(&m);ext=m.reg_num&7;
    if (ext<=1) {
      if (m.is_mem) JitEa(f,&m,d->j);
      JitOperand(f,&m,size);WasmArg(f,W_LOCAL_SET,0);
      WasmI64(f,1);WasmArg(f,W_LOCAL_SET,1);
      JitAluValue(f,5*ext,size,W_LOCAL_TEE);
      JitOperand(f,&m,size,TRUE);JitDefer(f,JIT_INC+ext,size,0x8D4);
    } else if (op==0xFF && (ext==2 || ext==4)) {
      JitMaterialize(f);
      if (ext==2) JitStackOperand(f,-8);
      if (m.is_mem) JitEa(f,&m,d->j);
      JitOperand(f,&m,8);
      if (ext==2) {JitPushAddr(f,8);WasmI64(f,d->j);JitRam(f,W_I64_STORE);}
      d->term=TRUE;
    } else if (op==0xFF && ext==6) {
      JitStackOperand(f,-stack_size);
      if (m.is_mem) JitEa(f,&m,d->j);
      JitOperand(f,&m,stack_size);JitPush(f,stack_size);
    } else return FALSE;
  } else if (0x50<=op<=0x5F) {
    if (op<0x58) {
      JitStackOperand(f,-stack_size);JitRegRd(f,reg_num,stack_size);
      JitPush(f,stack_size);
    } else {
      JitStackOperand(f);JitPop(f,stack_size);JitRegWr(f,reg_num,stack_size);
    }
  } else if (op==0x63) {
    JitModRm(&m,f);
    width=X86ImmLen(szv);JitOperand(f,&m,width);
    if (szv==8) JitSign(f,4);
    JitRegWr(f,m.reg_num,szv);
  } else if (0x70<=op<=0x7F) {
    target=JitImm(1);target+=d->j;
    JitBranch(f,op&15,target,d->j);
  } else if (op==0xEB || op==0xE9 || op==0xE8) {
    width=4;if (op==0xEB) width=1;
    target=JitImm(width);target+=d->j;
    if (op==0xE8) {
      JitMaterialize(f);JitStackOperand(f,-8);JitPushAddr(f,8);
      WasmI64(f,d->j);JitRam(f,W_I64_STORE);WasmI64(f,target);
    } else {
      d->top_loop=d->top_at>=0 && target==d->rip &&
	    d->top_target>=d->j;
      JitMaterialize(f);
      if (!d->top_loop) WasmI64(f,target);
    }
    d->term=TRUE;
  } else if (op==0xC3 || op==0xC2) {
    value=0;
    if (op==0xC2) value=JitImm(2)&0xFFFF;
    JitMaterialize(f);JitStackOperand(f);JitPop(f,8,value);d->term=TRUE;
  } else if (op==0xC9) {
    JitStackOperand(f,0,5);JitRegRd(f,5,8);JitRegWr(f,4,8);
    JitPop(f,stack_size);JitRegWr(f,5,stack_size);
  } else if (op==0x68 || op==0x6A) {
    width=X86ImmLen(stack_size);if (op==0x6A) width=1;
    value=JitImm(width);
    JitStackOperand(f,-stack_size);JitPushAddr(f,stack_size);
    WasmI64(f,value);JitMemIO(f,jit_store,stack_size);
  } else if (op==0x9C) {
    JitMaterialize(f);JitStackOperand(f,-8);JitPushAddr(f,8);
    WasmWordRd(f,jit_host.rfl);JitRam(f,W_I64_STORE);
  } else if (op==0x9D) {
    JitStackOperand(f);jit_flag_cnt=0;
    WasmI32(f,jit_host.rfl);JitPop(f,8);
    WasmImmOp(f,W_I64_AND,~0x10000);
    WasmImmOp(f,W_I64_OR,2);WasmMem(f,W_I64_STORE);
    WasmI64(f,d->j);d->if_break=d->term=TRUE;
  } else if (op==0xCF) {
    JitStackOperand(f,0,4,40);jit_flag_cnt=0;
    WasmI32(f,jit_host.rfl);JitSpAddr(f);JitRam(f,W_I64_LOAD,16);WasmMem(f,W_I64_STORE);
    JitSpAddr(f);JitRam(f,W_I64_LOAD);
    JitSpAddr(f);JitRam(f,W_I64_LOAD,24);JitRegWr(f,4,8);
    d->if_break=d->term=TRUE;
  } else if (op==0x8F) {
    JitModRm(&m);
    if (m.reg_num&7) return FALSE;
    JitStackOperand(f);JitPop(f,stack_size);
    if (m.is_mem) JitEa(f,&m,d->j);
    JitOperand(f,&m,stack_size,TRUE);
  } else if (op==0x69 || op==0x6B) {
    width=X86ImmLen(szv);if (op==0x6B) width=1;
    JitModRm(&m,f,width);value=JitImm(width);
    JitOperand(f,&m,szv);WasmArg(f,W_LOCAL_SET,0);
    WasmI64(f,value);WasmArg(f,W_LOCAL_SET,1);JitMulValue(f,szv,TRUE);
    WasmArg(f,W_LOCAL_GET,2);JitRegWr(f,m.reg_num,szv);
  } else if (0xA4<=op<=0xA7 || 0xAA<=op<=0xAF) {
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
  } else if (0xFA<=op<=0xFD) {
    value=0x400;if (op<=0xFB) value=0x200;
    JitMaterialize(f);
    WasmI32(f,jit_host.rfl);WasmWordRd(f,jit_host.rfl);
    if (op&1) WasmImmOp(f,W_I64_OR,value);
    else WasmImmOp(f,W_I64_AND,~value);
    WasmMem(f,W_I64_STORE);
    if (op==0xFB) {
      WasmI64(f,d->j);d->if_break=d->term=TRUE;
    }
  } else if (op==0xC0 || op==0xC1 || op==0xD0 || op==0xD1) {
    JitModRm(&m);
    cnt=1;
    if (op<0xD0) {
      cnt=JitImm(1);
      if (size==8) cnt&=63;
      else cnt&=31;
    }
    if (m.is_mem) JitEa(f,&m,d->j);
    JitShift(f,&m,size,m.reg_num&7,cnt);
  } else if ((op==0xD2 || op==0xD3) && JitImm(1,FALSE)>>3&7>=4) {
    JitMaterialize(f);JitModRm(&m,f);
    JitRegRd(f,1,1);WasmImmOp(f,W_I64_AND,63>>(size<8));
    WasmArg(f,W_LOCAL_SET,47);JitShift(f,&m,size,m.reg_num&7,-1);
  } else if (op==0xF6 || op==0xF7) {
    if (ext>=6) JitMaterialize(f);
    if (m.is_mem) {
      JitEa(f,&m,d->j);
      if (ext>=6 && !m.known_ram) JitRamOperand(f);
    }
    JitOperand(f,&m,size);
    if (ext==2) {
      WasmImmOp(f,W_I64_XOR,-1);
      JitOperand(f,&m,size,TRUE);
    } else if (ext==3) {
      WasmArg(f,W_LOCAL_SET,1);
      WasmI64(f,0);WasmArg(f,W_LOCAL_SET,0);JitAluValue(f,5,size);
      WasmArg(f,W_LOCAL_GET,2);JitOperand(f,&m,size,TRUE);JitDefer(f,1,size);
    } else {
      WasmArg(f,W_LOCAL_SET,0);
      if (ext<=5) {
	JitRegRd(f,0,size);WasmArg(f,W_LOCAL_SET,1);
	JitMulValue(f,size,ext==5);
      } else {
	JitRegRd(f,2,8);WasmArg(f,W_LOCAL_SET,6);
	JitRegRd(f,0,8);WasmArg(f,W_LOCAL_SET,1);
	WasmI64(f,size);WasmArg(f,W_LOCAL_SET,45);
	WasmI64(f,ext==7);WasmArg(f,W_LOCAL_SET,46);
	WasmCopy(f,jit_expr_X86Div,jit_expr_X86Div_SIZE);
	WasmByte(f,W_I64_EQZ);JitFaultExit(f);
      }
      WasmArg(f,W_LOCAL_GET,2);
      if (size==1) {
	if (ext>=6) { //DIV returns quotient in AL and remainder in AH.
	  JitMask(f,1);WasmArg(f,W_LOCAL_GET,1);
	  WasmImmOp(f,W_I64_SHL,8);WasmByte(f,W_I64_OR);
	}
	JitRegWr(f,0,2);
      } else {
	JitRegWr(f,0,size);WasmArg(f,W_LOCAL_GET,1);JitRegWr(f,2,size);
      }
    }
  } else if (op==0x98) {
    width=szv/2;
    JitRegRd(f,0,width);JitSign(f,width);JitRegWr(f,0,szv);
  } else if (op==0x99) {
    JitRegRd(f,0,szv);JitSign(f,szv);
    WasmImmOp(f,W_I64_SHR_S,63);JitRegWr(f,2,szv);
  } else if (op!=0x90 || d->rex) return FALSE;
  return TRUE;
}
