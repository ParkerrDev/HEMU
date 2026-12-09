#define JIT_CODE_SIZE 8192
#define JIT_INC   3
#define JIT_MUL   5
#define JIT_SHIFT 6

class CJitFlag
{
  I64 kind,size,live,op,n,base;
};

CJitFlag jit_flags[6]; //At most one surviving writer per arithmetic flag.
I64 jit_flag_cnt,jit_local_next;
U8 jit_code[JIT_CODE_SIZE+8]; //Padding for the final displacement read.
I64 jit_code_cnt;
Bool jit_bad_code;

I64 JitImm(I64 size,Bool advance=TRUE)
{//Read a signed immediate. The x87 decoder can peek at the ModR/M byte.
  I64 offset=jit_decode.j-jit_decode.rip,shift=64-size*8;
  if (advance) jit_decode.j+=size;
  if (offset<0 || offset+size>jit_code_cnt) {
    jit_bad_code=TRUE;
    return 0;
  }
  if (size==1) return *(jit_code+offset)(I8 *);
  return *(jit_code+offset)(I64 *)<<shift>>shift;
}

U0 JitModRm(CX86Operand *m,CWasmBuf *f=0,I64 immlen=0)
{
  I64 offset=jit_decode.j-jit_decode.rip;
  if (offset<0 || offset>jit_code_cnt) {
    jit_bad_code=TRUE;offset=jit_code_cnt;
  }
  offset=X86ModRm(m,jit_code+offset,jit_decode.rex)-jit_code;
  if (offset>jit_code_cnt) jit_bad_code=TRUE;
  jit_decode.j=jit_decode.rip+offset;
  if (f && m->is_mem) JitEa(f,m,jit_decode.j+immlen);
}

U0 JitFlagOperands(CWasmBuf *f,CJitFlag *p,Bool save)
{//Logical operations use only the result. A product also needs its upper half.
  I64 i,first=0,from=0,to=p->base;
  if (p->kind==2) first=2;
  else if (p->kind==JIT_MUL) first=1;
  if (!save) {from=to;to=0;}
  for (i=first;i<3;i++) {
    WasmArg(f,W_LOCAL_GET,from+i);WasmArg(f,W_LOCAL_SET,to+i);
  }
}

U0 JitDefer(CWasmBuf *f,I64 kind,I64 size,I64 mask=0x8D5,I64 op=0,I64 n=0)
{//Discard overwritten flags. Keep operands only for the writers still visible.
  I64 i,kept=0,used=0,slot=0;
  CJitFlag *p;
  for (i=0;i<jit_flag_cnt;i++) {
    p=&jit_flags[i];
    if (p->live&=~mask) {
      used|=1<<((p->base-JIT_FIRST_LOCAL)/3);
      if (kept!=i) MemCpy(&jit_flags[kept],p,sizeof(CJitFlag));
      kept++;
    }
  }
  while (used&1<<slot) slot++;
  p=&jit_flags[kept];jit_flag_cnt=kept+1;
  p->kind=kind;p->size=size;p->live=mask;p->op=op;p->n=n;
  p->base=JIT_FIRST_LOCAL+slot*3;
  if (p->base+3>jit_local_next) jit_local_next=p->base+3;
  JitFlagOperands(f,p,TRUE);
}

CJitFlag *JitFlagFind(I64 bit)
{
  I64 i;
  for (i=0;i<jit_flag_cnt;i++)
    if (jit_flags[i].live&bit) return &jit_flags[i];
  return 0;
}

U0 JitWriteFlags(CWasmBuf *f)
{
  I64 i;
  CJitFlag *p;
  for (i=0;i<jit_flag_cnt;i++) {
    p=&jit_flags[i];
    JitFlagOperands(f,p,FALSE);
    if (p->kind==JIT_SHIFT) JitShiftFlags(f,p->size,p->op,p->n,p->live);
    else if (p->kind==JIT_MUL) {
      JitKeepBits(f,jit_host.rfl,0x801);
      WasmI64(f,0xFFFFFFFFFFFFFFFF>>(64-p->size*8));WasmArg(f,W_LOCAL_SET,45);
      WasmI64(f,p->op<<(p->size*8-1));WasmArg(f,W_LOCAL_SET,46);
      WasmCopy(f,jit_expr_X86MulFlags,jit_expr_X86MulFlags_SIZE);
      WasmByte(f,W_I64_OR);WasmMem(f,W_I64_STORE);
    } else if (p->kind>=JIT_INC) JitFlags(f,p->kind-JIT_INC,p->size,TRUE);
    else JitFlags(f,p->kind,p->size);
  }
}

U0 JitMaterialize(CWasmBuf *f)
{
  jit_decode.flags_read=TRUE;JitWriteFlags(f);jit_flag_cnt=0;
}

//Pending CMP flags map directly to integer comparisons for these conditions.
U8 jit_cmp_cond[16]={0,0,W_I64_LT_U,W_I64_GE_U,W_I64_EQ,W_I64_NE,
	W_I64_LE_U,W_I64_GT_U,0,0,0,0,
	W_I64_LT_S,W_I64_GE_S,W_I64_LE_S,W_I64_GT_S};

U0 JitPendingCond(CWasmBuf *f,I64 cc)
{
  I64 op=0;
  CJitFlag *p=JitFlagFind(0x40);
  if (p) {
    if (p->kind==1 && p->live==0x8D5) {
      op=jit_cmp_cond[cc];
      if (op) {
	JitLocalValue(f,p->base,p->size,cc>=12);
	JitLocalValue(f,p->base+1,p->size,cc>=12);
	WasmByte(f,op);
	return;
      }
    }
    if (cc==4 || cc==5) {
      JitLocalValue(f,p->base+2,p->size);WasmByte(f,W_I64_EQZ);
      if (cc==5) WasmByte(f,W_I32_EQZ);
      return;
    }
  }
  JitMaterialize(f);JitCond(f,cc);
}

U0 JitSkip(CWasmBuf *f,Bool base=FALSE)
{//Subtract what joined branches skipped. Exits add a loop's past iterations.
  if (jit_decode.joined) {
    if (base) {WasmArg(f,W_LOCAL_GET,JIT_BASE);WasmByte(f,W_I64_ADD);}
    WasmArg(f,W_LOCAL_GET,JIT_SKIP);WasmByte(f,W_I64_SUB);
  }
}

U0 JitExit(CWasmBuf *f,I64 rip,I64 done,Bool invalidate=FALSE)
{//Write the completed prefix and return from the translated block.
  JitWriteFlags(f);
  WasmI32(f,jit_host.rip_addr);WasmI64(f,rip);WasmMem(f,W_I64_STORE);
  JitCacheRegs(f);
  if (invalidate) {
    WasmI64(f,jit_decode.rip);WasmArg(f,W_CALL,JIT_CALL_CodeChanged);
  }
  WasmI64(f,done);JitSkip(f,TRUE);WasmByte(f,W_RETURN);WasmByte(f,W_END);
}

U0 JitFaultExit(CWasmBuf *f)
{
  jit_decode.side_exit=TRUE;WasmArg(f,W_IF,0x40);
  JitExit(f,jit_decode.i,jit_decode.n);
}

U0 JitRamOperand(CWasmBuf *f,I64 span=1)
{
  WasmArg(f,W_LOCAL_GET,3);WasmImmOp(f,W_I64_GT_U,JIT_MEM_SIZE-span);
  JitFaultExit(f);
}

U0 JitStackOperand(CWasmBuf *f,I64 delta=0,I64 reg_num=4,I64 span=1)
{
  JitRegRd(f,reg_num,8);
  if (delta) WasmImmOp(f,W_I64_ADD,delta);
  WasmImmOp(f,W_I64_GT_U,JIT_MEM_SIZE-span);JitFaultExit(f);
}
