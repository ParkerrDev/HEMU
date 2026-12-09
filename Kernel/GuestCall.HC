U64 g_gc_fn,g_gc_args[8],g_gc_sentinel,g_gc_res;
I64 g_gc_argc,g_gc_state,g_gc_err,g_gc_budget,g_gc_steps;

U0 GuestCallRun()
{//Core zero enters a guest function at an interruptible boundary.
  CCpuState saved;
  I64 i;
  U64 old_bad=g_badop;
  MemCpy(&saved,&g_cpu_st[0],sizeof(CCpuState));
  g_gc_state=GC_RUNNING;
  for (i=g_gc_argc-1;i>=0;i--) StkPush(g_gc_args[i]);
  StkPush(g_gc_sentinel);
  rip=g_gc_fn;rfl&=~F_IF;halted=0;
  for (g_gc_steps=0;rip!=g_gc_sentinel && g_gc_steps<g_gc_budget &&
	!halted;g_gc_steps++)
    Step;
  if (rip==g_gc_sentinel) {
    g_gc_res=reg[0];
    g_gc_state=GC_DONE;
  } else {
    g_gc_err=GC_ERR_BUDGET;
    if (halted) g_gc_err=GC_ERR_FAULT;
    g_gc_state=GC_FAILED;
  }
  MemCpy(&g_cpu_st[0],&saved,sizeof(CCpuState));
  g_badop=old_bad;
  icount+=g_gc_steps;
  TimeRun(g_gc_steps);
}

I64 GuestCallTry()
{
  if (g_gc_state==GC_PENDING && !MyCore && halted<2 && rfl & F_IF)
    GuestCallRun;
  return g_gc_state;
}

I64 GuestCallPost(U64 fn,I64 argc,U64 argaddr,I64 budget)
{//Queue the call for the first safe point. Copy its arguments before returning.
  I64 i;
  if (g_gc_state==GC_PENDING || g_gc_state==GC_RUNNING) return -1;
  if (!fn || fn>=mem_size || !(0<=argc<=8) || argaddr>mem_size-argc*8)
    return -2;
  for (i=0;i<argc;i++) g_gc_args[i]=RdMem(argaddr+i*8,8);
  g_gc_fn=fn;g_gc_argc=argc;g_gc_budget=budget;
  if (budget<1000) g_gc_budget=1000;
  g_gc_res=g_gc_err=0;
  g_gc_state=GC_PENDING;
  return GuestCallTry;
}

U64 GuestCallAck()
{//Frees a finished call's slot and returns its result.
  if (g_gc_state==GC_DONE || g_gc_state==GC_FAILED) g_gc_state=GC_IDLE;
  return g_gc_res;
}

U64 GuestInfo(I64 which)
{//Read-only host probes.
  switch (which) {
    case 0:  return mem_size;
    case 1:  return RAM_SIZE; //Scratch starts above RAM.
    case 2:  return SCR_SIZE;
    case 4:  return msr_gsbase; //Current CCPU.
    case 5:  return rip;
    case 6:  return rfl;
    case 7:  return halted;
    case 8:  return icount;
    case 9:  return g_gc_state;
    case 11: return g_gc_err;
    case 12: return g_gc_steps;
    case 18: return mem;
  }
  return 0;
}
