#include "JitSlot"

import I64 RenderTry();
import I64 JitBlockCnt(I64 rip);

U0 JitChainForget(CJitSlot *slots,U64 *counts,I64 rip)
{//Saved engines keep 64-bit tags and counts in 65536 slots by the old fold.
  I64 i=(rip^rip>>16)&0xFFFF;
  U64 *tags=slots;
  if (counts) {
    if (tags[i]==rip) counts[i]=-1;
  } else if (slots) {
    slots+=JitSlotNum(rip);
    if (slots->state && slots->page==JitSlotPage(rip)) slots->state=JIT_BOUND-1;
  }
}

I64 JitChainRun(U32 *pc,CJitSlot *slots,U64 *counts,U8 *fast,U8 *gate,I64 request)
{//Run whole blocks within the device budget. A negative budget stops after IF changes.
  I64 limit=request<<32>>32,rip,slot,result,stop=0,i;
  U64 count,remaining;
  I64 (*block)(I64 budget);
  U32 *pcs=slots;
  if (limit<0) {limit=-limit;stop=1<<30;}
  if (limit>0x7FFFFFFF) return 0;
  remaining=limit;
  while (remaining) {
#ifdef JIT_RENDER
    if (*fast&gate[*pc&0xFFFF] && RenderTry)
      remaining--;
    else
#endif
    {
      rip=*pc;
      slot=JitSlotNum(rip);
#ifdef JIT_LEGACY
      i=(rip^rip>>16)&0xFFFF;
      if (pcs[i*2]!=rip) break;
      count=counts[i];
#endif
#ifdef JIT_PACKED
      count=JitSlotCnt(slots+slot,rip);
#endif
#ifdef JIT_PRIVATE
      count=JitBlockCnt(rip);
#endif
      if (count-1>=remaining) break; //Reject an empty slot or a block larger than the budget.
      block=slot;
      result=(*block)(remaining);
      count=result&0x3FFFFFFF;
      remaining-=count;
      if (!count || result&stop) break;
    }
  }
  return limit-remaining;
}
