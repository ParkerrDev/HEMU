#define JIT_BOUND 66
class CJitSlot
{//The slot index and high PC bits recover the whole 32-bit guest address.
  U16 page,state; //0 vacant, below JIT_BOUND warming, otherwise bound + count.
};

I64 JitSlotNum(I64 pc)
{
  return (pc^pc>>16)&0xFFFF;
}

I64 JitSlotCnt(CJitSlot *s,I64 pc)
{
  if (s->state && s->page==pc>>16) return s->state-JIT_BOUND;
  return -1;
}

I64 JitSlotWarm(CJitSlot *s,I64 pc,I64 visits)
{//A count of zero parks unsupported instructions until their code changes.
//Rivals for a slot share its warm count, so one of them still binds.
  if (!s->state || s->page!=pc>>16) {
    if (!(0<s->state<JIT_BOUND)) s->state=JIT_BOUND-visits;
    s->page=pc>>16;
  }
  if (s->state>=JIT_BOUND) return s->state-JIT_BOUND;
  if (++s->state==JIT_BOUND) return -1;
  return 0;
}
