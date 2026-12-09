U8 jit_local_groups[9]={5,4,0x7E,1,0x7C,30,0x7E,9,0x7C}; //Five local groups; the last varies.

I64 WasmLenSize(I64 n)
{//Bytes in a WebAssembly vector length.
  if (n) return 1+Bsr(n)/7;
  return 1;
}

U0 JitModule(CWasmBuf *f)
{//Write each function body directly into the finished module once.
  I64 locals=jit_local_next-45,len,run=f->cnt,probe,k,start=0,end;
  CJitSegment *s;
  CWasmBuf *m=&jit_module;
  m->cnt=0;
  WasmByte(f,0); //The probe follows the run code in the same scratch buffer.
  JitCodeGuard(f,jit_decode.rip,jit_decode.i);
  WasmI32(f,-2);WasmByte(f,W_RETURN);WasmByte(f,W_END);
  WasmI64(f,jit_decode.rip);WasmI64(f,jit_decode.n);
  WasmArg(f,W_CALL,JIT_CALL_BlockBind);WasmByte(f,W_I32_WRAP_I64);WasmByte(f,W_END);
  if (f->cnt>WASM_BUF_SIZE) {m->cnt=f->cnt;return;}
  probe=f->cnt-run;
  len=sizeof(jit_local_groups)+WasmLenSize(locals)+1+run+1;
  if (jit_host.shared) WasmCopy(m,jit_head_shared,sizeof(jit_head_shared));
  else WasmCopy(m,jit_head,sizeof(jit_head));
  WasmArg(m,10,1+WasmLenSize(len)+len+WasmLenSize(probe)+probe);
  WasmArg(m,2,len);WasmCopy(m,jit_local_groups,sizeof(jit_local_groups));
  WasmArg(m,-1,locals);WasmByte(m,0x7E);
  for (k=0;k<jit_segment_cnt;k++) {
    s=&jit_segments[k];end=run;
    if (k+1<jit_segment_cnt) end=s[1].guard;
    WasmCopy(m,f->data+start,s->at-start);
    WasmCopy(m,f->data+s->guard,end-s->guard);
    start=s->at;
  }
  WasmCopy(m,f->data+start,jit_segments[0].guard-start);WasmByte(m,W_END);
  WasmArg(m,-1,probe);WasmCopy(m,f->data+run,probe);
}
