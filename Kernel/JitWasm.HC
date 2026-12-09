#include "JitWasm.HH"

#define WASM_BUF_SIZE 262144

class CWasmBuf
{
  I64 cnt; //WASM_BUF_SIZE+1 marks a full buffer that rejected a write.
  U8 data[WASM_BUF_SIZE];
};

U0 WasmByte(CWasmBuf *buf,I64 value)
{
  if (buf->cnt<WASM_BUF_SIZE)
    buf->data[buf->cnt++]=value;
  else
    buf->cnt=WASM_BUF_SIZE+1;
}

U0 WasmArg(CWasmBuf *buf,I64 op,U64 value,Bool signed_leb=FALSE)
{//An immediate ends when its remaining bits are all zero or all sign bits.
  U64 fill=0,limit=127;
  if (signed_leb) {fill=value(I64)>>63;limit=63;}
  if (op>=0) {
    if (value^fill<=limit && buf->cnt<=WASM_BUF_SIZE-2) {
      *(buf->data+buf->cnt)(U16 *)=op|(value&127)<<8;
      buf->cnt+=2;
      return;
    }
    WasmByte(buf,op);
  }
  while (value^fill>limit) {
    WasmByte(buf,value|128);value=value>>7|fill<<57;
  }
  WasmByte(buf,value&127);
}

U0 WasmI32(CWasmBuf *buf,I64 value)
{
  WasmArg(buf,W_I32_CONST,value<<32>>32,TRUE);
}

U0 WasmI64(CWasmBuf *buf,I64 value)
{
  WasmArg(buf,W_I64_CONST,value,TRUE);
}

U0 WasmImmOp(CWasmBuf *f,I64 op,I64 value)
{//Apply an i64 instruction to the stack value and a constant operand.
  WasmI64(f,value);WasmByte(f,op);
}

U0 WasmMem(CWasmBuf *buf,I64 op,I64 offset=0,I64 align=3)
{
  WasmArg(buf,op,align);WasmArg(buf,-1,offset);
}

U0 WasmWordRd(CWasmBuf *f,I64 addr)
{
  WasmI32(f,addr);WasmMem(f,W_I64_LOAD);
}

U0 WasmCopy(CWasmBuf *buf,U8 *data,I64 cnt)
{
  if (cnt<0 || cnt>WASM_BUF_SIZE-buf->cnt) {
    buf->cnt=WASM_BUF_SIZE+1;
    return;
  }
  MemCpy(buf->data+buf->cnt,data,cnt);
  buf->cnt+=cnt;
}

U0 WasmCase(CWasmBuf *f,U8 *code,I64 *offsets,I64 op)
{//Inline the selected return expression of a HolyC switch.
  WasmCopy(f,code+offsets[op],offsets[op+1]-offsets[op]);
}
