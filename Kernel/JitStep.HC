//The translator's helpers for X86Step.HC, under the interpreter's names.
//Each emits code instead of computing. A value is a temporary local, a
//constant (jit_const) or a condition (jit_cc), and waits on the operand
//stack until its one use if nothing else comes between.

#define JIT_CONST -1
#define JIT_COND  -2
#define JIT_TMP	   9 //Temporaries 9 to 14 survive flag writes.

CX86Operand jit_m; //This instruction's ModR/M operand.
I64 jit_tmp,jit_pend[8],jit_pend_cnt,jit_const,jit_cc;
Bool jit_no,  //A helper met a form only the interpreter runs.
     jit_stk; //StkChk checked this instruction's stack.

#define rg	 jit_m.reg_num
#define isMem	 jit_m.is_mem
#define ea	 3
#define lockf	 jit_decode.lock
#define rex_base (jit_decode.rex<<3&8)
#define Peek	 (JitImm(1,FALSE)&255)

U0 JitFlush()
{//Store the values waiting on the operand stack in their locals.
  while (jit_pend_cnt)
    WasmArg(&jit_work,W_LOCAL_SET,jit_pend[--jit_pend_cnt]);
}

I64 JitNew()
{//The value just emitted waits on the operand stack.
  jit_pend[jit_pend_cnt++]=jit_tmp;
  return jit_tmp++;
}

U0 JitUse(I64 h)
{//Put value h on top of the operand stack.
  CWasmBuf *f=&jit_work;
  if (jit_pend_cnt && jit_pend[jit_pend_cnt-1]==h) {
    jit_pend_cnt--;
    return;
  }
  JitFlush;
  if (h==JIT_CONST) WasmI64(f,jit_const);
  else if (h==JIT_COND) {
    JitMaterialize(f);JitCond(f,jit_cc);WasmByte(f,W_I64_EXTEND_I32_U);
  } else WasmArg(f,W_LOCAL_GET,h);
}

U0 JitTo(I64 h,I64 local)
{
  if (h!=local) {
    JitUse(h);WasmArg(&jit_work,W_LOCAL_SET,local);
  }
}

U0 JitTo2(I64 a,I64 b)
{//a to local 0 and b to local 1, whichever is on top first.
  if (jit_pend_cnt && jit_pend[jit_pend_cnt-1]==a) {
    JitTo(a,0);JitTo(b,1);
  } else {
    JitTo(b,1);JitTo(a,0);
  }
}

I64 Const(I64 val)
{
  jit_const=val;
  return JIT_CONST;
}

I64 Here()
{//The return address.
  return Const(jit_decode.j);
}

U8 Fetch8()
{
  return JitImm(1)&255;
}

I64 FetchImm(I64 size)
{//A qword operand takes a dword, as in the interpreter.
  if (size>2) size=4;
  return JitImm(size);
}

I64 FetchU64()
{
  return JitImm(8);
}

U0 DecodeModRM(I64 immlen=0)
{
  JitModRm(&jit_m,&jit_work,immlen);
}

U0 AtomFault()
{
  jit_no=TRUE;
}

I64 RdReg(I64 i,I64 size)
{
  JitRegRd(&jit_work,i,size);
  return JitNew;
}

U0 WrReg(I64 i,I64 size,I64 val)
{//A compare at the head of a block writes nothing.
  if (!jit_decode.n) jit_decode.compare_head=FALSE;
  JitUse(val);JitRegWr(&jit_work,i,size);
}

I64 RdRM(I64 size)
{
  JitOperand(&jit_work,&jit_m,size);
  return JitNew;
}

U0 WrRM(I64 size,I64 val)
{
  JitUse(val);JitOperand(&jit_work,&jit_m,size,TRUE);
}

I64 SignExtTo64(I64 val,I64 size)
{
  JitUse(val);JitSign(&jit_work,size);
  return JitNew;
}

I64 SignOf(I64 val,I64 size)
{
  JitUse(val);JitSign(&jit_work,size);
  WasmImmOp(&jit_work,W_I64_SHR_S,63);
  return JitNew;
}

I64 Arith(I64 op,I64 a,I64 b,I64 size)
{//The value now and its flags when read. ADC and SBB need CF first.
  CWasmBuf *f=&jit_work;
  if (!jit_decode.n) jit_decode.compare_head=TRUE;
  if (op==2 || op==3) JitMaterialize(f);
  JitTo2(a,b);JitAluValue(f,op,size);
  if (op==2 || op==3) JitFlags(f,jit_alu_flags[op],size,FALSE,TRUE);
  else JitDefer(f,jit_alu_flags[op],size);
  return 2;
}

I64 RmRmw(I64 op,I64 arg,I64 size)
{//Read, change and write r/m. A LOCK is plain on unshared memory.
  CWasmBuf *f=&jit_work;
  I64 grp=op;
  if (!jit_decode.n) jit_decode.compare_head=op==7;
  if (op==2 || op==3) JitMaterialize(f);
  JitOperand(f,&jit_m,size);
  if (op==10) {
    WasmImmOp(f,W_I64_XOR,-1);JitOperand(f,&jit_m,size,TRUE);
    return 0;
  }
  if (op==11) {
    WasmArg(f,W_LOCAL_SET,1);WasmI64(f,0);WasmArg(f,W_LOCAL_SET,0);grp=5;
  } else {
    WasmArg(f,W_LOCAL_SET,0);
    if (op<8) JitTo(arg,1);
    else {
      WasmI64(f,1);WasmArg(f,W_LOCAL_SET,1);grp=(op-8)*5;
    }
  }
  if (op==7) JitAluValue(f,grp,size);
  else {
    JitAluValue(f,grp,size,W_LOCAL_TEE);JitOperand(f,&jit_m,size,TRUE);
  }
  if (op==2 || op==3) JitFlags(f,jit_alu_flags[op],size,FALSE,TRUE);
  else if (op&~1==8) JitDefer(f,JIT_INC+op-8,size,0x8D4);
  else JitDefer(f,jit_alu_flags[grp],size);
  return 0;
}

I64 Cond(I64 cc)
{//Evaluated where it is used.
  jit_cc=cc;
  return JIT_COND;
}

I64 Select(I64 c,I64 a,I64 b)
{
  CWasmBuf *f=&jit_work;
  if (jit_pend_cnt>=2 && jit_pend[jit_pend_cnt-2]==a &&
	jit_pend[jit_pend_cnt-1]==b)
    jit_pend_cnt-=2;
  else {
    JitUse(a);JitUse(b);
  }
  JitMaterialize(f);JitCond(f,jit_cc);WasmByte(f,W_SELECT);
  return JitNew;
}

I64 MulRes(I64 a,I64 b,I64 size,Bool sign,I64 *_high=0)
{//Low half in local 2, high half in local 1.
  JitTo2(a,b);JitMulValue(&jit_work,size,sign);
  if (_high) *_high=1;
  return 2;
}

Bool Div(I64 size,Bool sign,I64 *_quot,I64 *_rem,I64 start)
{//A divide fault, or a divisor not in RAM, leaves for the interpreter.
  CWasmBuf *f=&jit_work;
  JitMaterialize(f);
  if (isMem && !jit_m.known_ram) JitRamOperand(f);
  JitOperand(f,&jit_m,size);WasmArg(f,W_LOCAL_SET,0);
  JitRegRd(f,2,8);WasmArg(f,W_LOCAL_SET,6);
  JitRegRd(f,0,8);WasmArg(f,W_LOCAL_SET,1);
  WasmI64(f,size);WasmArg(f,W_LOCAL_SET,45);
  WasmI64(f,sign);WasmArg(f,W_LOCAL_SET,46);
  WasmCopy(f,jit_expr_X86Div,jit_expr_X86Div_SIZE);
  WasmByte(f,W_I64_EQZ);JitFaultExit(f);
  *_quot=2;*_rem=1;
  return TRUE;
}

U0 AxDx(I64 lo,I64 hi,I64 size)
{
  CWasmBuf *f=&jit_work;
  JitUse(lo);
  if (size==1) {
    JitMask(f,1);JitUse(hi);WasmImmOp(f,W_I64_SHL,8);
    WasmByte(f,W_I64_OR);JitRegWr(f,0,2);
  } else {
    JitRegWr(f,0,size);JitUse(hi);JitRegWr(f,2,size);
  }
}

U0 DoShift(I64 op,I64 cnt,I64 size)
{//Rotates by CL stay in the interpreter.
  CWasmBuf *f=&jit_work;
  if (cnt==JIT_CONST)
    JitShift(f,&jit_m,size,op,jit_const&63>>(size<8));
  else if (op<4)
    jit_no=TRUE;
  else {
    JitMaterialize(f);JitUse(cnt);WasmImmOp(f,W_I64_AND,63>>(size<8));
    WasmArg(f,W_LOCAL_SET,47);JitShift(f,&jit_m,size,op,-1);
  }
}

U0 DoBit(I64 op,I64 bit,I64 size)
{//A memory bit string reaches past the operand. CF takes the old bit.
  CWasmBuf *f=&jit_work;
  I64 width=size;
  if (op<0) {
    jit_no=TRUE;
    return;
  }
  JitMaterialize(f);JitUse(bit);
  if (isMem) { //A register bit offset is signed.
    if (bit!=JIT_CONST) JitSign(f,size);
    WasmArg(f,W_LOCAL_TEE,1);WasmImmOp(f,W_I64_SHR_S,3);
    WasmArg(f,W_LOCAL_GET,3);WasmByte(f,W_I64_ADD);WasmArg(f,W_LOCAL_SET,3);
    WasmArg(f,W_LOCAL_GET,1);WasmImmOp(f,W_I64_AND,7);width=1;
  } else WasmImmOp(f,W_I64_AND,size*8-1);
  WasmArg(f,W_LOCAL_SET,1);
  JitOperand(f,&jit_m,width);WasmArg(f,W_LOCAL_SET,0);
  JitKeepBits(f,jit_host.rfl,1);
  WasmArg(f,W_LOCAL_GET,0);WasmArg(f,W_LOCAL_GET,1);WasmByte(f,W_I64_SHR_U);
  WasmImmOp(f,W_I64_AND,1);WasmByte(f,W_I64_OR);
  WasmMem(f,W_I64_STORE);
  if (op) {
    WasmArg(f,W_LOCAL_GET,0);
    WasmI64(f,1);WasmArg(f,W_LOCAL_GET,1);WasmByte(f,W_I64_SHL);
    if (op==2) {WasmImmOp(f,W_I64_XOR,-1);WasmByte(f,W_I64_AND);}
    else if (op==1) WasmByte(f,W_I64_OR);
    else WasmByte(f,W_I64_XOR);
    JitOperand(f,&jit_m,width,TRUE);
  }
}

U0 StkChk(I64 delta)
{//Leave before any operand read if the stack is not in RAM.
  JitStackOperand(&jit_work,delta);jit_stk=TRUE;
}

U0 StkPush(I64 val,I64 size=8)
{
  CWasmBuf *f=&jit_work;
  if (!jit_stk) JitStackOperand(f,-size);
  if (val==JIT_CONST) {
    JitPushAddr(f,size);WasmI64(f,jit_const);JitMemIO(f,jit_store,size);
  } else {
    JitUse(val);JitPush(f,size);
  }
}

I64 StkPop(I64 size=8)
{
  JitStackOperand(&jit_work);JitPop(&jit_work,size);
  return JitNew;
}

U0 RspAdd(I64 delta)
{
  if (delta) JitRspAdd(&jit_work,delta);
}

U0 Jump(I64 target)
{//The block ends with the next RIP on the operand stack.
  JitMaterialize(&jit_work);JitUse(target);jit_decode.term=TRUE;
}

U0 JumpRel(I64 disp)
{//A jump back to the start closes the block's top loop.
  CJitDecode *d=&jit_decode;
  I64 target=d->j+disp;
  d->top_loop=d->op!=0xE8 && d->top_at>=0 && target==d->rip &&
	d->top_target>=d->j;
  JitMaterialize(&jit_work);
  if (!d->top_loop) WasmI64(&jit_work,target);
  d->term=TRUE;
}

U0 Branch(I64 cc,I64 disp)
{
  JitBranch(&jit_work,cc,jit_decode.j+disp,jit_decode.j);
}

I64 FlagsGet()
{
  JitMaterialize(&jit_work);WasmWordRd(&jit_work,jit_host.rfl);
  return JitNew;
}

U0 FlagsSet(I64 val)
{//POPF can enable interrupts, so the block ends after it.
  CWasmBuf *f=&jit_work;
  jit_flag_cnt=0;JitUse(val);
  WasmImmOp(f,W_I64_AND,~0x10000);WasmImmOp(f,W_I64_OR,2);
  WasmArg(f,W_LOCAL_SET,JIT_VALUE);WasmI32(f,jit_host.rfl);
  WasmArg(f,W_LOCAL_GET,JIT_VALUE);WasmMem(f,W_I64_STORE);
  WasmI64(f,jit_decode.j);jit_decode.if_break=jit_decode.term=TRUE;
}

U0 FlagBit(I64 bit,Bool on)
{//STI ends the block so a pending interrupt is taken.
  CWasmBuf *f=&jit_work;
  JitMaterialize(f);WasmI32(f,jit_host.rfl);WasmWordRd(f,jit_host.rfl);
  if (on) WasmImmOp(f,W_I64_OR,bit);
  else WasmImmOp(f,W_I64_AND,~bit);
  WasmMem(f,W_I64_STORE);
  if (on && bit==F_IF) {
    WasmI64(f,jit_decode.j);jit_decode.if_break=jit_decode.term=TRUE;
  }
}
