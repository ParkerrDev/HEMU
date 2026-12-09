class CJitHost
{//Words shared with the host, which reads them by index.
  I64 reg,rfl,rip_addr,gbase,fs,gs,tsc,cw,xmm_lo,xmm_hi,fpr,fsp,sw,
	shared,span,ins_cnt;
} jit_host;
#include "JitWasm"
#include "JitLink.HH"
#include "X86Wide"
#include "X86Math" //JitBuild inlines these HolyC functions into guest blocks.

CWasmBuf jit_module,jit_work; //Scratch from block to module assembly.

class CJitDecode
{
  I64 rip,i,j,n,op,size,rex,rep,seg;
  I64 loop_cc,loop_fall,top_at,top_target,top_count;
  I64 reg_used,reg_dirty,fstack,fused,fdirty;
  Bool fcache,fx,x87,two,term,if_break,compare_head,top_loop,side_exit;
  Bool no_top_loop,retry_fpr,flags_read,lazy_loop,no_join,joined,lock;
};

CJitDecode jit_decode;

#include "JitFlags"
#include "JitRegs"
#include "JitDecode"
#include "JitBlock"
#include "JitModule"
#include "X86Float"
#include "JitFpu"
#include "JitInt"
#include "JitStep"
#include "X86Step"
#include "JitDispatch"

I64 *JitConfig()
{
  return &jit_host;
}

U8 *JitInput()
{
  return jit_code;
}

U8 *JitOutput()
{
  return jit_module.data;
}

U0 JitReset()
{
  MemSet(jit_slots,0,sizeof(jit_slots));
}

Bool JitCodeMatches(I64 cnt)
{//The host copies current bytes to the input and the saved bytes to the output.
  return !MemCmp(jit_code,JitOutput,cnt);
}

I64 JitDispatch()
{
  jit_module.cnt=0;
  if (jit_host.shared)
    WasmCopy(&jit_module,jit_chain_shared,sizeof(jit_chain_shared));
  else WasmCopy(&jit_module,jit_chain,sizeof(jit_chain));
  return jit_module.cnt;
}

I64 JitBuild(I64 rip,I64 cnt,Bool no_fpr_cache=FALSE)
{
  I64 attempt,byte,prefix,at,handled;
  Bool pfx66,no_top_loop=FALSE,no_join=FALSE;
  CJitDecode *d=&jit_decode;
  CWasmBuf *f=&jit_work;
  jit_code_cnt=cnt;
  jit_host.span=0;jit_host.ins_cnt=0;
  if (cnt<0 || cnt>JIT_CODE_SIZE) return 0;
  for (attempt=0;attempt<4;attempt++) {
    jit_bad_code=FALSE;
    jit_flag_cnt=0;jit_local_next=JIT_FIRST_LOCAL;
    MemSet(d,0,sizeof(CJitDecode));d->fcache=!no_fpr_cache;
    d->rip=d->i=rip;d->loop_cc=d->top_at=-1;
    d->no_top_loop=no_top_loop;d->no_join=no_join;jit_join_cnt=0;
    jit_segment_cnt=1;jit_segments[0].start=rip;jit_segments[0].at=0;
    f->cnt=0;
    while (d->n<400) {
      while (jit_join_cnt && jit_joins[jit_join_cnt-1].target<=d->i)
	if (!JitJoinClose(f)) {
	  no_join=TRUE;
	  goto jit_retry;
	}
      d->j=d->i;
      d->rex=0;d->two=FALSE;d->rep=0;d->lock=FALSE;pfx66=FALSE;
      d->seg=0;
      for (prefix=1;prefix<=16;prefix++) {
	byte=JitImm(1)&255;
	if (byte==0x66) pfx66=TRUE;
	else if (byte==0x64 || byte==0x65) {
	  if (byte==0x64) d->seg=jit_host.fs;
	  else d->seg=jit_host.gs;
	  if (!d->seg) d->seg=-1; //This host did not provide the segment base.
	} else if (byte==0xF3) d->rep=1;
	else if (byte==0xF2) d->rep=2;
	else if (byte==0xF0) d->lock=TRUE;
	else if (byte==0x2E || byte==0x36 || byte==0x3E || byte==0x26) {}
	else if (0x40<=byte<=0x4F) {
	  d->rex=byte;
	  break;
	} else break;
      }
      if (prefix>15 || jit_bad_code || d->seg<0) break;
      if (d->rex) byte=JitImm(1)&255;
      d->op=byte;
      if (d->op==0x0F) {
	d->two=TRUE;d->op=JitImm(1)&255;
      }
      if (d->lock && (jit_host.shared || !AtomOp(d->two<<8|d->op) ||
	    JitImm(1,FALSE)&0xC0==0xC0))
	break;
      d->size=4;
      if (d->rex&8) d->size=8;
      else if (pfx66) d->size=2;
      at=f->cnt;jit_no=jit_stk=FALSE;jit_tmp=JIT_TMP;jit_pend_cnt=0;
      if (!d->two && 0xD8<=d->op<=0xDF) {
	if (d->fcache && d->fx) {
	  no_fpr_cache=TRUE;
	  goto jit_retry;
	}
	handled=JitFpuOp(f);
      } else if ((handled=JitSysOp(f))<0)
	handled=X86Step(d->two<<8|d->op,d->size,d->i) && !jit_no;
      if (!handled) f->cnt=at; //Drop a partly translated instruction.
      //An early exit must expose precisely its executed prefix. Time reads
      //and interrupt changes likewise need to return to the device scheduler.
      if (d->top_at>=0 && (d->side_exit || d->x87 || d->fx || d->if_break ||
	    d->two && d->op==0x31 || !d->two && d->op==0xFA)) {
	no_top_loop=TRUE;
	goto jit_retry;
      }
      if (d->retry_fpr) {
	no_fpr_cache=TRUE;
	goto jit_retry;
      }
      if (!handled || jit_bad_code) break;
      d->i=d->j;d->n++;
      if (d->term) break;
    }
    if (d->top_at>=0 && !d->top_loop) {
      no_top_loop=TRUE;
      goto jit_retry;
    }
    if (jit_join_cnt) { //The block ended before a join.
      no_join=TRUE;
      goto jit_retry;
    }
    if (jit_bad_code) return 0; //A truncated input can grow.
    if (!d->n) {
      jit_host.span=16; //An unsupported first instruction is at most 15 bytes.
      return 0;
    }
    if (d->loop_cc>=0 && d->side_exit) {
      WasmI64(f,rip);WasmI64(f,d->loop_fall);JitCond(f,d->loop_cc);
      WasmByte(f,W_SELECT);d->loop_cc=-1;
    }
    if (d->loop_cc>=0 && d->fcache && d->fstack) {
      no_fpr_cache=TRUE;
      goto jit_retry;
    }
    //Both loops can exit before the first write to a cached register.
    if (d->top_loop || d->rep || d->joined) d->reg_used|=d->reg_dirty;
    JitFinish(f);
    if (f->cnt>WASM_BUF_SIZE) return 0;
    JitModule(f);
    if (jit_module.cnt>WASM_BUF_SIZE) return 0;
    jit_host.span=d->i-rip;jit_host.ins_cnt=d->n;
    return jit_module.cnt;
jit_retry:
    ;
  }
  return 0;
}
