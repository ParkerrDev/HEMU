#include "JitSlot"

CJitSlot jit_slots[JIT_SLOTS_NUM];

I64 JitBlockCnt(I64 rip)
{
  return JitSlotCnt(&jit_slots[JitSlotNum(rip)],rip);
}

I64 JitBlockBind(I64 rip,I64 cnt)
{
  I64 slot=JitSlotNum(rip);
  CJitSlot *s=&jit_slots[slot];
  if (s->page==JitSlotPage(rip) && s->state==JIT_BOUND+cnt) return -1;
  s->page=JitSlotPage(rip);s->state=JIT_BOUND+cnt;
  return slot;
}

I64 JitBoundSlot(I64 rip,Bool forget=FALSE)
{//Only the owner of an aliased slot can invalidate it.
  I64 slot=JitSlotNum(rip);
  CJitSlot *s=&jit_slots[slot];
  if (!s->state || s->page!=JitSlotPage(rip)) return -1;
  if (forget) s->state=0;
  return slot;
}

I64 JitBlockWarm(I64 rip)
{//Compile on the third visit. A failed translation has a count of zero.
  return JitSlotWarm(&jit_slots[JitSlotNum(rip)],rip,3);
}

#include "JitChain"
