#define F_CF 0x0001
#define F_PF 0x0004
#define F_AF 0x0010
#define F_ZF 0x0040
#define F_SF 0x0080
#define F_IF 0x0200
#define F_DF 0x0400
#define F_OF 0x0800

I64 X86ImmLen(I64 size)
{//A qword arithmetic operand has a dword immediate.
  if (size<4) return size;
  return 4;
}

Bool AtomOp(I64 op)
{//Opcodes that accept LOCK. Each handler faults on its other forms.
  if (op<0x38 && op&7<=1) return TRUE;
  switch (op) {
    case 0x80...0x83:case 0x86:case 0x87:
    case 0xF6:case 0xF7:case 0xFE:case 0xFF:
    case 0x1AB:case 0x1B3:case 0x1BA:case 0x1BB:
      return TRUE;
  }
  return FALSE;
}

#ifdef HEMU_JIT
class CX86Operand
{
  I64 reg_num,r_m,base,index,shift,disp;
  Bool is_mem,rip_rel,known_ram;
};

U8 *X86ModRm(CX86Operand *m,U8 *pc,I64 prefix)
#else
Bool DecodeModRM(I64 immlen=0)
#endif
{//The translator keeps base and index. The interpreter uses their values now.
#ifndef HEMU_JIT
  CCpuState *cpu=&g_cpu_st[MyCore];
  U8 *pc=mem+cpu->f_rip;
  I64 prefix=cpu->f_rex;
#endif
  I64 byte=*pc++,mod=byte>>6,reg_num=byte>>3&7|prefix<<1&8,
	r_m=byte&7|prefix<<3&8,base=r_m,index=-1,shift=0,disp=0,sib;
#ifdef HEMU_JIT
  m->reg_num=reg_num;m->r_m=r_m;
  if (!(m->is_mem=mod!=3)) return pc;
#else
  cpu->f_rg=reg_num;
  if (!(cpu->f_is_mem=mod!=3)) {
    cpu->f_rip++;cpu->f_rm=r_m;
    return FALSE;
  }
#endif
  if (base&7==4) {
    sib=*pc++;shift=sib>>6;
    index=sib>>3&7|prefix<<2&8;
    if (index==4) index=-1;
    base=sib&7|prefix<<3&8;
    if (base&7==5 && !mod) base=-1;
  } else if (base&7==5 && !mod) base=-2;
  if (mod==1) disp=*(pc++)(I8 *);
  else if (mod==2 || base<0) {
    disp=*(pc)(I32 *);pc+=4;
  }
#ifdef HEMU_JIT
  m->base=base;m->index=index;m->shift=shift;m->disp=disp;
  m->rip_rel=base==-2;
  return pc;
#else
  cpu->f_rip=pc-mem;
  if (base>=0) disp+=cpu->f_reg[base];
  else if (base==-2) disp+=cpu->f_rip+immlen;
  if (index>=0) disp+=cpu->f_reg[index]<<shift;
  cpu->f_ea=cpu->f_g_segbase+disp;
  return base==4;
#endif
}
