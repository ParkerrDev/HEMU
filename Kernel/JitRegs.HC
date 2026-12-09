#define JIT_MEM_SIZE 402653184
#define JIT_RC 19
#define JIT_FSP_LOCAL 35
#define JIT_FPC 37
#define JIT_VALUE 15
#define JIT_SKIP 7 //Instructions joined branches skipped.
#define JIT_BASE 8 //A loop's instructions before this iteration.
#define JIT_FVALUE 36

#define HEMU_JIT
#include "X86Decode"

U0 JitRegRd(CWasmBuf *f,I64 reg_num,I64 size)
{
  Bool high=size==1 && !jit_decode.rex && 4<=reg_num<8;
  if (high) reg_num-=4;
  jit_decode.reg_used|=1<<reg_num&~jit_decode.reg_dirty;
  WasmArg(f,W_LOCAL_GET,JIT_RC+reg_num);
  if (high) WasmImmOp(f,W_I64_SHR_U,8);
  JitMask(f,size);
}

U0 JitRegWr(CWasmBuf *f,I64 reg_num,I64 size)
{//A dword clears the high half. Byte and word writes preserve their neighbors.
  I64 mask=1<<(size*8)-1;
  Bool high=size==1 && !jit_decode.rex && 4<=reg_num<8;
  JitMask(f,size);
  if (high) {
    reg_num-=4;mask<<=8;WasmImmOp(f,W_I64_SHL,8);
  }
  if (size<4) {
    jit_decode.reg_used|=1<<reg_num&~jit_decode.reg_dirty;
    WasmArg(f,W_LOCAL_GET,JIT_RC+reg_num);
    WasmImmOp(f,W_I64_AND,~mask);WasmByte(f,W_I64_OR);
  }
  jit_decode.reg_dirty|=1<<reg_num;
  WasmArg(f,W_LOCAL_SET,JIT_RC+reg_num);
}

U0 JitRspAdd(CWasmBuf *f,I64 delta)
{
  JitRegRd(f,4,8);WasmImmOp(f,W_I64_ADD,delta);
  JitRegWr(f,4,8);
}

U0 JitSpAddr(CWasmBuf *f)
{
  JitRegRd(f,4,8);WasmByte(f,W_I32_WRAP_I64);
}

U0 JitEa(CWasmBuf *f,CX86Operand *m,I64 end_rip)
{
  I64 disp=m->disp;
  if (m->rip_rel) disp+=end_rip;
  if (m->base>=0) {
    JitRegRd(f,m->base,8);
    if (disp) WasmImmOp(f,W_I64_ADD,disp);
  } else WasmI64(f,disp);
  if (m->index>=0) {
    JitRegRd(f,m->index,8);
    if (m->shift) WasmImmOp(f,W_I64_SHL,m->shift);
    WasmByte(f,W_I64_ADD);
  }
  if (jit_decode.seg) {
    WasmWordRd(f,jit_decode.seg);WasmByte(f,W_I64_ADD);
  }
  WasmArg(f,W_LOCAL_SET,3);
  m->known_ram=!jit_decode.seg && m->base<0 && m->index<0 &&
	0<=disp<JIT_MEM_SIZE;
}

U0 JitMemAddr(CWasmBuf *f)
{
  WasmArg(f,W_LOCAL_GET,3);WasmByte(f,W_I32_WRAP_I64);
}

U8 jit_load[4]={W_I64_LOAD8_U,W_I64_LOAD16_U,W_I64_LOAD32_U,W_I64_LOAD};
U8 jit_store[4]={W_I64_STORE8,W_I64_STORE16,W_I64_STORE32,W_I64_STORE};

U0 JitRam(CWasmBuf *f,I64 op,I64 offset=0,I64 align=3)
{//Guest RAM begins at a fixed displacement in this memory instance.
  WasmMem(f,op,jit_host.gbase+offset,align);
}

U0 JitMemIO(CWasmBuf *f,U8 *ops,I64 size,I64 offset=0)
{
  I64 align=Bsf(size);
  JitRam(f,ops[align],offset,align);
}

U0 JitOperand(CWasmBuf *f,CX86Operand *m,I64 size,Bool write=FALSE,
	Bool reg_field=FALSE)
{//Route one r/m operand. A statically known RAM address needs no device branch.
  I64 type=0x7E,num;
  if (reg_field || !m->is_mem) {
    if (reg_field) num=m->reg_num;
    else num=m->r_m;
    if (write) JitRegWr(f,num,size);
    else JitRegRd(f,num,size);
    return;
  }
  if (write) {WasmArg(f,W_LOCAL_SET,JIT_VALUE);type=0x40;}
  if (!m->known_ram) {
    WasmArg(f,W_LOCAL_GET,3);WasmImmOp(f,W_I64_LT_U,JIT_MEM_SIZE);
    WasmArg(f,W_IF,type);
  }
  JitMemAddr(f);
  if (write) {WasmArg(f,W_LOCAL_GET,JIT_VALUE);JitMemIO(f,jit_store,size);}
  else JitMemIO(f,jit_load,size);
  if (!m->known_ram) {
    WasmByte(f,W_ELSE);WasmArg(f,W_LOCAL_GET,3);WasmI64(f,size);
    if (write) {
      WasmArg(f,W_LOCAL_GET,JIT_VALUE);WasmArg(f,W_CALL,JIT_CALL_WrMem);
    } else WasmArg(f,W_CALL,JIT_CALL_RdMem);
    WasmByte(f,W_END);
  }
}

U0 JitFTop(CWasmBuf *f,I64 delta)
{//Physical x87 register index for the logical stack entry.
  WasmArg(f,W_LOCAL_GET,JIT_FSP_LOCAL);
  if (delta) WasmImmOp(f,W_I64_ADD,delta);
  WasmImmOp(f,W_I64_AND,7);
}

U0 JitFAddr(CWasmBuf *f,I64 index)
{
  JitFTop(f,index);
  WasmImmOp(f,W_I64_SHL,3);WasmByte(f,W_I32_WRAP_I64);
}

U0 JitRegTransfer(CWasmBuf *f,I64 local,Bool load,Bool floating=FALSE)
{//The address on the stack belongs to one live guest register.
  if (load) {
    if (floating) WasmMem(f,W_F64_LOAD,jit_host.fpr);
    else WasmMem(f,W_I64_LOAD);
    WasmArg(f,W_LOCAL_SET,local);
  } else {
    WasmArg(f,W_LOCAL_GET,local);
    if (floating) WasmMem(f,W_F64_STORE,jit_host.fpr);
    else WasmMem(f,W_I64_STORE);
  }
}

U0 JitFReg(CWasmBuf *f,I64 index,Bool write=FALSE)
{//With caching, each live x87 slot has one WebAssembly local.
  I64 slot=(jit_decode.fstack+index)&7;
  jit_decode.x87=TRUE;
  if (jit_decode.fcache) {
    if (write) {
      jit_decode.fdirty|=1<<slot;WasmArg(f,W_LOCAL_SET,JIT_FPC+slot);
    } else {
      if (!(jit_decode.fdirty&1<<slot)) jit_decode.fused|=1<<slot;
      WasmArg(f,W_LOCAL_GET,JIT_FPC+slot);
    }
  } else {
    if (write) WasmArg(f,W_LOCAL_SET,JIT_FVALUE);
    JitFAddr(f,index);
    if (write) JitRegTransfer(f,JIT_FVALUE,FALSE,TRUE);
    else WasmMem(f,W_F64_LOAD,jit_host.fpr);
  }
}

U0 JitFInc(CWasmBuf *f,I64 delta)
{
  jit_decode.x87=TRUE;
  if (jit_decode.fcache)
    jit_decode.fstack=(jit_decode.fstack+delta)&7;
  else {
    JitFTop(f,delta);WasmArg(f,W_LOCAL_SET,JIT_FSP_LOCAL);
  }
}

U0 JitFPush(CWasmBuf *f)
{
  JitFInc(f,-1);JitFReg(f,0,TRUE);
}

U0 JitFStatus(CWasmBuf *f)
{
  jit_decode.x87=TRUE;
  WasmWordRd(f,jit_host.sw);
  WasmImmOp(f,W_I64_AND,~0x3800);
  JitFTop(f,jit_decode.fstack);
  WasmImmOp(f,W_I64_SHL,11);WasmByte(f,W_I64_OR);
}

U0 JitCacheRegs(CWasmBuf *f,Bool load=FALSE)
{//Load incoming operands at entry, then expose completed writes at each exit.
  I64 bits=jit_decode.reg_dirty,i;
  if (load) bits=jit_decode.reg_used;
  for (;bits;bits&=bits-1) {
    i=Bsf(bits);WasmI32(f,jit_host.reg+i*8);
    JitRegTransfer(f,JIT_RC+i,load);
  }
  if (!jit_decode.x87) return;
  if (load) {
    WasmI32(f,jit_host.fsp);JitRegTransfer(f,JIT_FSP_LOCAL,TRUE);
  }
  if (jit_decode.fcache) {
    bits=jit_decode.fdirty;
    if (load) bits=jit_decode.fused;
    for (;bits;bits&=bits-1) {
      i=Bsf(bits);JitFAddr(f,i);JitRegTransfer(f,JIT_FPC+i,load,TRUE);
    }
  }
  if (!load && (!jit_decode.fcache || jit_decode.fstack)) {
    WasmI32(f,jit_host.fsp);
    if (jit_decode.fcache) JitFTop(f,jit_decode.fstack);
    else WasmArg(f,W_LOCAL_GET,JIT_FSP_LOCAL);
    WasmMem(f,W_I64_STORE);
  }
}
