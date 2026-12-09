#define JIT_BOUND 66
#define JIT_SLOTS_NUM 0x40000
class CJitSlot
{//Index and page are the two halves of a 32-bit PC times an odd constant.
  U16 page,state; //0 vacant, below JIT_BOUND warming, otherwise bound + count.
};

I64 JitSlotNum(I64 pc)
{
  return (pc*0x9E3779B1&0xFFFFFFFF)>>14;
}

I64 JitSlotPage(I64 pc)
{
  return pc*0x9E3779B1&0x3FFF;
}

I64 JitSlotCnt(CJitSlot *s,I64 pc)
{
  if (s->state && s->page==JitSlotPage(pc)) return s->state-JIT_BOUND;
  return -1;
}

I64 JitSlotWarm(CJitSlot *s,I64 pc,I64 visits)
{//A count of zero parks unsupported instructions until their code changes.
//Rivals for a slot share its warm count, so one of them still binds.
  if (!s->state || s->page!=JitSlotPage(pc)) {
    if (!(0<s->state<JIT_BOUND)) s->state=JIT_BOUND-visits;
    s->page=JitSlotPage(pc);
  }
  if (s->state>=JIT_BOUND) return s->state-JIT_BOUND;
  if (++s->state==JIT_BOUND) return -1;
  return 0;
}
