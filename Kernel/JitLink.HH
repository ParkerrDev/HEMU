//Raw WebAssembly signatures for a translated block.
import I64 RdMem(I64 addr,I64 size);
import U0 WrMem(I64 addr,I64 size,I64 value);
import U0 CodeChanged(I64 pc);
import I64 BlockBind(I64 pc,I64 count);
import U64 X86DivHigh(U64 high,U64 low,U64 divisor);
extern I64 run(I64 budget);
extern I32 probe();
