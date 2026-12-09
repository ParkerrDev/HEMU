U0 AtomFault()
{//Retain unsupported atomic operands without a partial update.
  g_badop=0xF0;
  halted=2;
}

Bool AtomOp(I64 op)
{//Opcodes that accept LOCK. Each handler faults on its other forms.
  if (op<0x38 && op&7<=1) return TRUE;
  switch (op) {
    case 0x0F:case 0x80...0x83:case 0x86:case 0x87:
    case 0xF6:case 0xF7:case 0xFE:case 0xFF:
    case 0x1AB:case 0x1B3:case 0x1BA:case 0x1BB:
      return TRUE;
  }
  return FALSE;
}

U64 RmRmw(I64 op,U64 arg,I64 size)
{//Read-modify-write of the r/m operand, atomic with LOCK and for XCHG.
//op is the ALU group, or 8 INC, 9 DEC, 10 NOT, 11 NEG, 12 XCHG.
//A split field needs a lone CPU or exclusive ownership of all RAM.
  U64 addr=ea,flags=rfl,mask=SizeMask(size),old,res,word,*ptr;
  I64 shift;
  Bool atomic=lockf || op==12 && isMem,split=FALSE;
  if (atomic) {
    if (addr>=mem_size) addr&=0xFFFFFFFFFF;
    if (!isMem || op==7 || addr>=mem_size || size>mem_size-addr) {
      AtomFault;
      return 0;
    }
    split=addr&7+size>8;
    if (split && g_ncore>1 && (g_ncore>NCORES || !__bus_lock)) {
      AtomFault;
      return 0;
    }
    ptr=mem+addr&~7;shift=(addr&7)*8;
  }
  while (TRUE) {
    rfl=flags;
    if (!atomic || split) old=RdRM(size)&mask;
    else {
      word=*ptr;
      old=word>>shift&mask;
    }
    switch (op) {
      case 8: case 9: //INC and DEC keep carry.
	res=Arith((op-8)*5,old,1,size);
	rfl=rfl&~F_CF|flags&F_CF;
	break;
      case 10: res=~old; break;
      case 11: res=Arith(5,0,old,size); break;
      case 12: res=arg; break;
      default: res=Arith(op,old,arg,size);
    }
    if (op==7) return old;
    if (!atomic || split) {
      WrRM(size,res);
      break;
    }
    if (__a_cmpxchg64(ptr,word,word&~(mask<<shift)|(res&mask)<<shift)==word)
      break;
  }
  if (op==12) WrReg(rg,size,old);
  if (split && g_ncore>1) __bus_unlock;
  return old;
}

U0 DoBit(I64 op,U64 bit,I64 size)
{//Memory bit strings may extend beyond the instruction's operand width.
  U64 old,mask,flags=rfl;
  if (op<0 || op>3 || lockf && !op) {
    AtomFault;
    return;
  }
  if (isMem) {
    ea+=SignExtTo64(bit,size)>>3;
    bit&=7;
    size=1;
  } else
    bit&=size*8-1;
  mask=1<<bit;
  switch (op) {
    case 0: old=RdRM(size); break;
    case 1: old=RmRmw(1,mask,size); break;
    case 2: old=RmRmw(4,~mask,size); break;
    case 3: old=RmRmw(6,mask,size); break;
  }
  if (halted<2) rfl=flags&~F_CF|(old&mask!=0);
}
