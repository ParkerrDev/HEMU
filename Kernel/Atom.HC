U0 AtomFault()
{//Retain unsupported atomic operands without a partial update.
  g_badop=0xF0;
  halted=2;
}

Bool AtomSplit(U64 addr,I64 size)
{//A single aligned 64-bit CAS must cover this field, entirely in RAM.
  return addr&7+size>8 || addr&~7+8>mem_size;
}

I64 AtomAddr(I64 size)
{//A split SMP field requires coordinated ownership of all guest RAM.
  U64 addr=ea;
  if (addr>=mem_size) addr&=0xFFFFFFFFFF;
  if (!isMem || addr>=mem_size || size>mem_size-addr) {
    AtomFault;
    return -1;
  }
  if (addr&(size-1) && AtomSplit(addr,size) && g_ncore!=1) {
    if (!(1<g_ncore<=NCORES) || !__bus_lock) {
      AtomFault;
      return -1;
    }
  }
  return addr;
}

U0 AtomEnd(U64 addr,I64 size)
{//Release only after this instruction's register and flag writes retire.
  if (g_ncore>1 && addr&(size-1) && AtomSplit(addr,size))
    __bus_unlock;
}

#define ATOM_OR    0x00
#define ATOM_AND   0x10
#define ATOM_XOR   0x20
#define ATOM_ADD   0x30
#define ATOM_XCHG  0x40
#define ATOM_CAS   0x50

U64 AtomPart(U64 addr,U64 arg,U64 expected,I64 size,I64 op)
{//Wide fields need a lone CPU or coordinated exclusive RAM ownership.
//Contained fields use masked CAS to preserve neighboring changes.
  I64 shift=(addr&7)*8;
  U64 *ptr=mem+addr&~7,mask=SizeMask(size),field,word,old,res,found;
  Bool single=AtomSplit(addr,size);
  if (single) {
    word=RdMem(addr,size);
    shift=0;
  } else
    word=__a_or64(ptr,0);
  field=mask<<shift;
  while (TRUE) {
    old=word>>shift&mask;
    switch (op) {
      case ATOM_OR:res=old|arg;break;
      case ATOM_AND:res=old&arg;break;
      case ATOM_XOR:res=old^arg;break;
      case ATOM_ADD:res=old+arg;break;
      case ATOM_CAS:
	if (old!=expected) return old;
      default:res=arg;
    }
    res=word&~field|res<<shift&field;
    if (single) {
      WrMem(addr,size,res);
      return old;
    }
    found=__a_cmpxchg64(ptr,word,res);
    if (found==word) return old;
    word=found;
  }
}

Bool AtomOp(I64 op)
{
  if (op<0x38 && op&7<=1) return TRUE;
  switch (op) {
    case 0x0F:case 0x80:case 0x81:case 0x83:case 0x86:case 0x87:
    case 0xF6:case 0xF7:case 0xFE:case 0xFF:
    case 0x1AB:case 0x1B0:case 0x1B1:case 0x1B3:case 0x1BA:case 0x1BB:
    case 0x1C0:case 0x1C1:case 0x1C7:
      return TRUE;
  }
  return FALSE;
}

U64 AtomWord(U64 addr,I64 size,I64 op,U64 val,U64 expected=0)
{//Contained aligned fields map directly to WebAssembly's atomic instructions.
  U8 *p=mem+addr;
  if (addr&(size-1)) return AtomPart(addr,val,expected,size,op);
  switch (op+size) {
    case ATOM_OR+1: return __a_or8(p,val);
    case ATOM_OR+2: return __a_or16(p,val);
    case ATOM_OR+4: return __a_or32(p,val);
    case ATOM_OR+8: return __a_or64(p,val);
    case ATOM_AND+1: return __a_and8(p,val);
    case ATOM_AND+2: return __a_and16(p,val);
    case ATOM_AND+4: return __a_and32(p,val);
    case ATOM_AND+8: return __a_and64(p,val);
    case ATOM_XOR+1: return __a_xor8(p,val);
    case ATOM_XOR+2: return __a_xor16(p,val);
    case ATOM_XOR+4: return __a_xor32(p,val);
    case ATOM_XOR+8: return __a_xor64(p,val);
    case ATOM_ADD+1: return __a_add8(p,val);
    case ATOM_ADD+2: return __a_add16(p,val);
    case ATOM_ADD+4: return __a_add32(p,val);
    case ATOM_ADD+8: return __a_add64(p,val);
    case ATOM_XCHG+1: return __a_xchg8(p,val);
    case ATOM_XCHG+2: return __a_xchg16(p,val);
    case ATOM_XCHG+4: return __a_xchg32(p,val);
    case ATOM_XCHG+8: return __a_xchg64(p,val);
    case ATOM_CAS+1: return __a_cmpxchg8(p,expected,val);
    case ATOM_CAS+2: return __a_cmpxchg16(p,expected,val);
    case ATOM_CAS+4: return __a_cmpxchg32(p,expected,val);
    case ATOM_CAS+8: return __a_cmpxchg64(p,expected,val);
  }
  return 0;
}

U8 atom_arith[7]={ATOM_ADD,ATOM_OR,ATOM_ADD,ATOM_ADD,ATOM_AND,ATOM_ADD,ATOM_XOR};

U0 RmArith(I64 op,U64 arg,I64 size)
{//The atomic primitive returns the old operand used to set flags.
  I64 addr;
  U64 old,res,val=arg,carry=rfl&F_CF;
  if (lockf) {
    if (op==7) {AtomFault;return;}
    addr=AtomAddr(size);
    if (addr<0) return;
    if (op==2) val+=carry;
    else if (op==3) val=-arg-carry;
    else if (op==5) val=-arg;
    old=AtomWord(addr,size,atom_arith[op],val);
  } else
    old=RdRM(size);
  res=Arith(op,old,arg,size);
  if (!lockf && op!=7) WrRM(size,res);
  if (lockf) AtomEnd(addr,size);
}

U0 RmUnary(I64 op,I64 size)
{//INC/DEC preserve carry; NOT preserves all flags.
  I64 addr;
  U64 old,res,found,carry=rfl&F_CF;
  if (lockf) {
    addr=AtomAddr(size);
    if (addr<0) return;
    if (op<2) old=AtomWord(addr,size,ATOM_ADD,1-2*op);
    else if (op==2) old=AtomWord(addr,size,ATOM_XOR,-1);
    else {
      old=AtomWord(addr,size,ATOM_OR,0);
      while (TRUE) {
	found=AtomWord(addr,size,ATOM_CAS,-old,old);
	if (found==old) break;
	old=found;
      }
    }
  } else
    old=RdRM(size);
  if (op<2) {
    res=Arith(op*5,old,1,size); //INC and DEC use ADD and SUB.
    rfl=rfl&~F_CF|carry;
  } else if (op==2) res=~old;
  else res=Arith(5,0,old,size);
  if (lockf) AtomEnd(addr,size);
  else WrRM(size,res);
}

U0 RmXchg(I64 size,Bool add=FALSE)
{//XCHG memory is always atomic. XADD needs LOCK for the same guarantee.
  I64 addr,op=ATOM_XCHG;
  U64 old,arg=RdReg(rg,size),res=arg;
  Bool atomic=lockf || isMem && !add;
  if (atomic) {
    addr=AtomAddr(size);
    if (addr<0) return;
    if (add) op=ATOM_ADD;
    old=AtomWord(addr,size,op,arg);
  } else
    old=RdRM(size);
  WrReg(rg,size,old);
  if (add) res=Arith(0,old,arg,size);
  if (atomic) AtomEnd(addr,size);
  else WrRM(size,res);
}

U0 RmCmpXchg(I64 size,Bool pair=FALSE)
{//CMPXCHG8B compares EDX:EAX and writes ECX:EBX.
  I64 addr;
  U64 old,expected,arg;
  if (pair) {
    if (!isMem || rg&7!=1) {AtomFault;return;}
    expected=reg[2]<<32|reg[0].u32[0];
    arg=reg[1]<<32|reg[3].u32[0];
  } else {
    expected=RdReg(0,size);arg=RdReg(rg,size);
  }
  if (lockf) {
    addr=AtomAddr(size);
    if (addr<0) return;
    old=AtomWord(addr,size,ATOM_CAS,arg,expected);
  } else {
    old=RdRM(size);
    if (expected==old) WrRM(size,arg);
    else if (isMem) WrRM(size,old); //Memory cycles write on failure, too.
  }
  if (pair) {
    rfl&=~F_ZF;
    if (expected==old) rfl|=F_ZF;
    else {reg[0]=old.u32[0];reg[2]=old>>32;}
  } else {
    Arith(7,expected,old,size);
    if (expected!=old) WrReg(0,size,old);
  }
  if (lockf) AtomEnd(addr,size);
}

U0 RmCmpXchg16B()
{//An aligned pair still needs exclusive ownership when LOCK is used.
  I64 addr;
  U64 lo,hi;
  Bool owner=lockf && g_ncore>1;
  if (!isMem || rg&7!=1 || ea&15) {AtomFault;return;}
  addr=AtomAddr(16);
  if (addr<0) return;
  if (owner && (!(1<g_ncore<=NCORES) || !__bus_lock)) {
    AtomFault;
    return;
  }
  lo=RdMem(addr,8);hi=RdMem(addr+8,8);
  rfl&=~F_ZF;
  if (lo==reg[0] && hi==reg[2]) {
    lo=reg[3];hi=reg[1];
    rfl|=F_ZF;
  } else {
    reg[0]=lo;reg[2]=hi;
  }
  WrMem(addr,8,lo);WrMem(addr+8,8,hi);
  if (owner) __bus_unlock;
}

U0 DoBit(I64 op,U64 bit,I64 size)
{//Memory bit strings may extend beyond the instruction's operand width.
  I64 addr,offset;
  U64 old,mask;
  if (op<0 || op>3 || lockf && (!op || !isMem)) {
    AtomFault;
    return;
  }
  if (isMem) {
    offset=SignExtTo64(bit,size);
    ea+=offset>>3;
    bit&=7;
    size=1;
  } else
    bit&=size*8-1;
  mask=1<<bit;
  if (lockf) {
    addr=AtomAddr(size);
    if (addr<0) return;
    if (op==1) old=__a_or8(mem+addr,mask);
    else if (op==2) old=__a_and8(mem+addr,~mask);
    else old=__a_xor8(mem+addr,mask);
  } else {
    old=RdRM(size);
    if (op==1) WrRM(size,old|mask);
    else if (op==2) WrRM(size,old&~mask);
    else if (op==3) WrRM(size,old^mask);
  }
  if (old&mask) rfl|=F_CF;
  else rfl&=~F_CF;
}
