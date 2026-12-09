class CJitSegment
{
  I64 start,at,guard;
};

CJitSegment jit_segments[8]; //A start of -1 marks the top loop's exit.
I64 jit_segment_cnt;

U0 JitSegment(CWasmBuf *f,I64 start,I64 done)
{//Guard the bytes from start to the next segment, which a store may change.
  CJitSegment *segment=&jit_segments[jit_segment_cnt++];
  segment->start=start;segment->at=f->cnt;
  JitExit(f,start,done,TRUE); //Insert the guard at JitFinish.
}

class CJitJoin
{
  I64 target,n,at;
};

CJitJoin jit_joins[4];
I64 jit_join_cnt;

Bool JitJoinOpen(CWasmBuf *f,I64 cc,I64 target,I64 fall)
{//A short forward branch skips to its join in one wasm block, not a side exit.
  CJitDecode *d=&jit_decode;
  CJitJoin *j=&jit_joins[jit_join_cnt];
  if (d->no_join || jit_join_cnt>=4 || jit_segment_cnt>6 || target-fall>255 ||
	jit_join_cnt && target>jit_joins[jit_join_cnt-1].target)
    return FALSE;
  d->joined=TRUE;j->target=target;j->n=d->n+1;jit_join_cnt++;
  JitMaterialize(f);
  WasmArg(f,W_BLOCK,0x40);JitCond(f,cc);WasmArg(f,W_IF,0x40);
  WasmArg(f,W_LOCAL_GET,JIT_SKIP);WasmI64(f,0);j->at=f->cnt-1;
  WasmByte(f,W_I64_ADD);WasmArg(f,W_LOCAL_SET,JIT_SKIP);
  WasmArg(f,W_BR,1);WasmByte(f,W_END);
  JitSegment(f,fall,d->n+1);
  return TRUE;
}

Bool JitJoinClose(CWasmBuf *f)
{//Both paths meet with flags written. The taken one skipped k instructions.
  CJitDecode *d=&jit_decode;
  CJitJoin *j=&jit_joins[--jit_join_cnt];
  I64 k=d->n-j->n;
  if (j->target!=d->i || k>63 || d->x87) return FALSE;
  JitMaterialize(f);WasmByte(f,W_END);
  if (j->at<WASM_BUF_SIZE) f->data[j->at]=k;
  if (jit_segments[jit_segment_cnt-1].start<d->i) {
    if (jit_segment_cnt>=8) return FALSE;
    JitSegment(f,d->i,d->n);
  }
  return TRUE;
}

U0 JitBranch(CWasmBuf *f,I64 cc,I64 target,I64 fall)
{
  CJitDecode *d=&jit_decode;
  CJitSegment *segment;
  if (target>fall) {
    if (d->top_at<0 && !d->no_top_loop && d->n==1 && d->compare_head) {
      JitMaterialize(f);JitCond(f,cc);WasmArg(f,W_IF,0x40);
      d->top_at=f->cnt;d->top_target=target;d->top_count=d->n+1;
      segment=&jit_segments[jit_segment_cnt++];
      segment->start=-1;segment->at=f->cnt;
      WasmByte(f,W_END);
      return;
    }
    if (JitJoinOpen(f,cc,target,fall)) return;
    if (d->top_at<0 && jit_segment_cnt<8) {
      d->side_exit=TRUE;JitPendingCond(f,cc);
      WasmArg(f,W_IF,0x40);JitExit(f,target,d->n+1);
      JitSegment(f,fall,d->n+1);
      return;
    }
  }
  if (target==d->rip) {
    d->lazy_loop=!d->flags_read && !d->side_exit &&
	  JitFlagFind(0x40) && (cc==4 || cc==5);
    if (!d->lazy_loop) JitMaterialize(f);
    d->loop_cc=cc;d->loop_fall=fall;
  } else {
    JitMaterialize(f);WasmI64(f,target);WasmI64(f,fall);JitCond(f,cc);WasmByte(f,W_SELECT);
  }
  d->term=TRUE;
}

U0 JitCodeGuard(CWasmBuf *f,I64 rip,I64 end)
{
  U8 *bytes=jit_code+rip-jit_decode.rip;
  I64 i=0,align=3,size,len=end-rip;
  U64 word;
  WasmArg(f,W_BLOCK,0x40);WasmArg(f,W_BLOCK,0x40);
  if (0<len<8) align=Bsr(len);
  size=1<<align;
  while (i<len) {
    if (i+size>len) i=len-size; //Overlap the last word. Never read past the code.
    word=*(bytes+i)(U64 *)&0xFFFFFFFFFFFFFFFF>>(64-size*8);
    WasmI32(f,jit_host.gbase+rip+i);WasmMem(f,jit_load[align],0,0);
    WasmImmOp(f,W_I64_NE,word);WasmArg(f,W_BR_IF,0);
    i+=size;
  }
  WasmArg(f,W_BR,1);WasmByte(f,W_END);
}

U0 JitCount(CWasmBuf *f,I64 prefix=0)
{
  WasmArg(f,W_LOCAL_GET,4);WasmImmOp(f,W_I64_MUL,jit_decode.n);
  if (prefix) WasmImmOp(f,W_I64_ADD,prefix);
  JitSkip(f);
}

U0 JitAnother(CWasmBuf *f)
{
  WasmArg(f,W_LOCAL_GET,4);WasmImmOp(f,W_I64_LT_U,1024);
  WasmArg(f,W_LOCAL_GET,4);WasmImmOp(f,W_I64_ADD,1);
  WasmImmOp(f,W_I64_MUL,jit_decode.n);
  WasmArg(f,W_LOCAL_GET,jit_local_next-1);WasmByte(f,W_I64_LE_U);
  WasmByte(f,W_I32_AND);
}

U0 JitLoopRip(CWasmBuf *f)
{
  WasmI32(f,jit_host.rip_addr);WasmI64(f,jit_decode.rip);
  if (!jit_decode.top_loop) {
    WasmI64(f,jit_decode.loop_fall);JitCond(f,jit_decode.loop_cc);
    WasmByte(f,W_SELECT);
  }
  WasmMem(f,W_I64_STORE);
}

U0 JitFinish(CWasmBuf *f)
{
  I64 k,next,entry_end;
  CJitSegment *segment;
  Bool loop=jit_decode.top_loop || jit_decode.loop_cc>=0;
  if (loop) {
    jit_local_next++; //Keep the budget while local zero holds arithmetic operands.
    WasmArg(f,W_LOCAL_GET,4);WasmImmOp(f,W_I64_ADD,1);
    WasmArg(f,W_LOCAL_SET,4);
    if (jit_decode.joined) {
      WasmArg(f,W_LOCAL_GET,JIT_BASE);WasmImmOp(f,W_I64_ADD,jit_decode.n);
      WasmArg(f,W_LOCAL_SET,JIT_BASE);
    }
    JitCodeGuard(f,jit_decode.rip,jit_decode.i);
    if (jit_decode.lazy_loop) JitWriteFlags(f);
    JitLoopRip(f);JitCacheRegs(f);
    WasmI64(f,jit_decode.rip);WasmArg(f,W_CALL,JIT_CALL_CodeChanged);
    JitCount(f);WasmByte(f,W_RETURN);WasmByte(f,W_END);
    JitAnother(f);
    if (!jit_decode.top_loop) {
      if (jit_decode.lazy_loop) JitPendingCond(f,jit_decode.loop_cc);
      else JitCond(f,jit_decode.loop_cc);
      WasmByte(f,W_I32_AND);
    }
    WasmArg(f,W_BR_IF,0);WasmByte(f,W_END);
    if (jit_decode.lazy_loop) JitMaterialize(f);
    JitLoopRip(f);JitCacheRegs(f);JitCount(f);
  } else {
    if (jit_decode.term) {
      WasmArg(f,W_LOCAL_SET,3);WasmI32(f,jit_host.rip_addr);
      WasmArg(f,W_LOCAL_GET,3);WasmMem(f,W_I64_STORE);
    } else {
      JitMaterialize(f);WasmI32(f,jit_host.rip_addr);
      WasmI64(f,jit_decode.i);WasmMem(f,W_I64_STORE);
    }
    JitCacheRegs(f);WasmI64(f,jit_decode.n|jit_decode.if_break<<30);JitSkip(f);
  }
  //The module interleaves these entry guards with the original body slices.
  for (k=0;k<jit_segment_cnt;k++) {
    segment=&jit_segments[k];segment->guard=f->cnt;
    if (segment->start<0) { //The top loop's exit.
      WasmI32(f,jit_host.rip_addr);WasmI64(f,jit_decode.top_target);
      WasmMem(f,W_I64_STORE);JitCacheRegs(f);
      JitCount(f,jit_decode.top_count);WasmByte(f,W_RETURN);
    } else {
      entry_end=jit_decode.i;
      for (next=k+1;next<jit_segment_cnt;next++)
	if (jit_segments[next].start>=0) {
	  entry_end=jit_segments[next].start;
	  break;
	}
      JitCodeGuard(f,segment->start,entry_end);
    }
    if (!k) {
      WasmI64(f,jit_decode.rip);WasmArg(f,W_CALL,JIT_CALL_CodeChanged);
      WasmI64(f,0);WasmByte(f,W_RETURN);WasmByte(f,W_END);
      JitCacheRegs(f,TRUE);
      if (loop) {
	WasmArg(f,W_LOCAL_GET,0);WasmArg(f,W_LOCAL_SET,jit_local_next-1);
	WasmArg(f,W_LOOP,0x40);
      }
    }
  }
}
