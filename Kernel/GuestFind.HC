//Hash-table records verified by GuestRecordsOk against the live guest.
#define HTT_EXPORT_SYS_SYM	1
#define HTT_GLBL_VAR	8
#define HTT_CLASS	0x10
#define HTT_FUN		0x40
#define TASK_SIGNATURE_VAL	0x536B7354

#define HASH_NEXT	0
#define HASH_STR	8
#define HASH_TYPE	16
#define TBL_NEXT	0
#define TBL_MASK	8
#define TBL_BODY	24
#define CLASS_MEMBERS	88
#define ML_NEXT		0
#define ML_STR		40

//Adam's table. Its next is the assembler's (Compiler/AsmInit.HC).
U64 sym_tbl;
I64 sym_ml_offset,sym_class_base,sym_fun_exe,sym_fun_args,sym_var_data,
      sym_export_val;

Bool GuestRange(U64 addr,U64 size)
{//Subtract only after validating the starting address.
  return addr<=mem_size && size<=mem_size-addr;
}

U64 GuestU64(U64 a)
{
  if (GuestRange(a,8)) return GuestLoad64(mem+a);
  return 0;
}

U64 GuestU32(U64 a)
{
  if (GuestRange(a,4)) return GuestLoad32(mem+a);
  return 0;
}

Bool GuestStrIs(U64 a,GUEST_CHAR *st)
{//Whether the guest's string at a is st.
  I64 i;
  for (i=0;i<256 && a<mem_size && mem[a]==*st;i++,a++,st++)
    if (!*st) return TRUE;
  return FALSE;
}

U64 GuestHashStr(GUEST_CHAR *st)
{//SYS_HASH_STR: shift left through the carry and add each byte.
  U64 res=0;
  while (*st) res=(res<<1|res>>63)+*st++;
  return res+(res>>16)+(res>>15&1);
}

U64 GuestNamedRecord(U64 p,GUEST_CHAR *name,I64 str_off,I64 limit,I64 mask=0)
{//CHash and CMemberLst both begin with a next pointer.
  while (p && p<mem_size && limit--) {
    if ((!mask || GuestU32(p+HASH_TYPE)&mask) && GuestStrIs(GuestU64(p+str_off),name))
      return p;
    p=GuestU64(p);
  }
  return 0;
}

U64 GuestHashFind(GUEST_CHAR *st,I64 mask)
{//Search Adam's table and its parents with one hash of the name.
  I64 i;
  U64 e,t=sym_tbl,hash=GuestHashStr(st);
  if (!mask) return 0;
  for (i=0;t && i<16;i++,t=GuestU64(t+TBL_NEXT)) {
    e=GuestU64(GuestU64(t+TBL_BODY)+(hash&GuestU64(t+TBL_MASK))*8);
    if (e=GuestNamedRecord(e,st,HASH_STR,0x100000,mask)) return e;
  }
  return 0;
}

U64 GuestMemberLst(U64 c,GUEST_CHAR *member)
{//MemberFind: the CMemberLst record of a member of a class or its bases.
  I64 i;
  U64 m;
  for (i=0;c && i<16;i++) {
    if (m=GuestNamedRecord(GuestU64(c+CLASS_MEMBERS),member,ML_STR,4096)) return m;
    if (sym_class_base<=0)
      break;
    c=GuestU64(c+sym_class_base);
  }
  return 0;
}

U64 GuestSymAddr(GUEST_CHAR *st,I64 type,I64 off)
{//A named symbol's address, falling back to an exported assembler label.
  U64 e=GuestHashFind(st,type);
  if (e) return GuestU64(e+off);
  if (e=GuestHashFind(st,HTT_EXPORT_SYS_SYM)) return GuestU64(e+sym_export_val);
  return 0;
}

U64 GuestFun(GUEST_CHAR *st)
{
  return GuestSymAddr(st,HTT_FUN,sym_fun_exe);
}

I64 GuestArgCnt(GUEST_CHAR *st)
{//How many arguments the guest's function takes, -1 if it is no function.
  U64 e=GuestHashFind(st,HTT_FUN);
  if (!e)
    return -1;
  return GuestU32(e+sym_fun_args);
}

U64 GuestVar(GUEST_CHAR *st)
{
  return GuestSymAddr(st,HTT_GLBL_VAR,sym_var_data);
}

I64 GuestMember(GUEST_CHAR *cls,GUEST_CHAR *member)
{//Offset of a member in the guest's class, -1 if it has none.
  U64 m=GuestMemberLst(GuestHashFind(cls,HTT_CLASS),member);
  if (!m || !sym_ml_offset)
    return -1;
  return GuestU64(m+sym_ml_offset);
}

I64 GuestMlOffset()
{//CMemberLst.offset: 80 on V5.03, more on forks that add members before it.
//It is where CMemberLst's own members offset and size say they are.
  I64 o;
  U64 c=GuestHashFind("CMemberLst",HTT_CLASS),
	m_offset=GuestMemberLst(c,"offset"),m_size=GuestMemberLst(c,"size");
  if (m_offset && m_size)
    for (o=48;o<=160;o+=2)
      if (GuestU64(m_offset+o)==o && GuestU64(m_size+o)==o+8) return o;
  return 0;
}

Bool GuestRecordsOk()
{//Whether the guest's classes agree with the records above.
  return GuestMember("CHash","next")==HASH_NEXT &&
	GuestMember("CHash","str")==HASH_STR &&
	GuestMember("CHash","type")==HASH_TYPE &&
	GuestMember("CHashTable","next")==TBL_NEXT &&
	GuestMember("CHashTable","mask")==TBL_MASK &&
	GuestMember("CHashTable","body")==TBL_BODY &&
	GuestMember("CHashClass","member_lst_and_root")==CLASS_MEMBERS &&
	GuestMember("CMemberLst","next")==ML_NEXT &&
	GuestMember("CMemberLst","str")==ML_STR;
}

Bool GuestTblChainOk(U64 t)
{//Whether t starts a chain of tables that ends.
  I64 n;
  U64 mask,body;
  for (n=0;t && n<16;n++) {
    mask=GuestU64(t+TBL_MASK);body=GuestU64(t+TBL_BODY);
    if (!mask || mask>=0x400000 || mask&(mask+1) ||
	!body || !GuestRange(body,(mask+1)*8))
      return FALSE;
    if (!(t=GuestU64(t+TBL_NEXT))) return TRUE;
  }
  return FALSE;
}

I64 GuestTaskTbl(U64 task)
{//Takes a CTask's chain of tables: the member whose chain holds a class
//CTask that says that member is hash_table. Returns its offset, else 0.
  I64 off;
  for (off=8;off<4096;off+=8) {
    sym_tbl=GuestU64(task+off);
    if (GuestTblChainOk(sym_tbl) && (sym_ml_offset=GuestMlOffset()) && GuestRecordsOk() &&
	  GuestMember("CTask","hash_table")==off)
      return off;
  }
  sym_tbl=0;
  return 0;
}

Bool GuestSymInit(U64 task)
{//Finds Adam's table from task, else from any CTask in RAM.
  I64 off;
  U64 a;
  sym_class_base=0;
  if (!(off=GuestTaskTbl(task)))
    for (a=0;a<RAM_SIZE-16;a+=8)
      if (GuestU32(a+8)==TASK_SIGNATURE_VAL && GuestU64(a)==a &&
	    (off=GuestTaskTbl(a)))
	break;
  if (!off)
    return FALSE;
  sym_fun_exe=GuestMember("CHashFun","exe_addr");
  sym_fun_args=GuestMember("CHashFun","arg_cnt");
  sym_var_data=GuestMember("CHashGlblVar","data_addr");
  sym_export_val=GuestMember("CHashExport","val");
  if (sym_fun_exe<=0 || sym_fun_args<=0 || sym_var_data<=0 ||
	sym_export_val<=0)
    return FALSE;
  sym_class_base=GuestMember("CHashClass","base_class");
  a=GuestU64(GuestU64(GuestVar("adam_task"))+off);
  if (GuestTblChainOk(a))
    sym_tbl=a;
  return TRUE;
}

class CGuestAddr
{//Addresses of the guest's globals HEMU reads and writes.
  I64 ms_pos,ms_pos_text,ms_presnap,ms_lb,ms_rb,ms_hard_installed,ms_irq,
	jiffies,hpet_freq,hpet_initial,winmgr_ideal_refresh_tS,winmgr_last_refresh_tS,
	gr_dc2,gr_win_z_buf,gr_image,gr_dc1,gr_zoomed_dc,gr_zoom,sys_winmgr_task;
} guest;

class CGuestD3
{
  I64 x,y,z;
} of_d3;

Bool GuestMembersGet(GUEST_CHAR *cls,GUEST_CHAR *names,I64 *_res,I64 cnt,
      GUEST_CHAR *var=NULL,Bool all=TRUE)
{//Resolve a double-NUL-terminated list against one guest class.
  U64 c=GuestHashFind(cls,HTT_CLASS),base=0,m;
  if (var) base=GuestVar(var);
  while (cnt--) {
    if (!*names) return FALSE;
    if ((m=GuestMemberLst(c,names)) && (!var || base)) *_res=base+GuestU64(m+sym_ml_offset);
    else {
      if (all) return FALSE;
      *_res=0;
    }
    _res++;
    while (*names++);
  }
  return !*names;
}

U64 GuestVarMember(GUEST_CHAR *var,GUEST_CHAR *cls,GUEST_CHAR *member)
{//Address of a member of a global, 0 if either is missing.
  U64 res=GuestVar(var);
  I64 off=GuestMember(cls,member);
  if (!res || off<0)
    return 0;
  return res+off;
}

Bool GuestNamesFind(U64 task)
{//Resolve the fields the host uses in this guest.
  if (!GuestSymInit(task)) return FALSE;
  guest.sys_winmgr_task=GuestVar("sys_winmgr_task");
  return guest.sys_winmgr_task &&
	GuestMembersGet("CCntsGlbls","jiffies\0HPET_freq\0HPET_initial\0",&guest.jiffies,3,"cnts",FALSE) &&
	GuestMembersGet("CGrGlbls","dc2\0win_z_buf\0scrn_image\0dc1\0zoomed_dc\0scrn_zoom\0",
	      &guest.gr_dc2,6,"gr",FALSE) &&
	GuestMembersGet("CMsHardStateGlbls","installed\0irqs_working\0",&guest.ms_hard_installed,2,"ms_hard",FALSE) &&
	guest.ms_hard_installed && guest.jiffies && guest.gr_dc2 &&
	GuestMembersGet("CD3I64","x\0y\0z\0",&of_d3.x,sizeof(of_d3)/8) &&
	GuestMembersGet("CMsStateGlbls","pos\0pos_text\0presnap\0lb\0rb\0",&guest.ms_pos,5,"ms") &&
	GuestMembersGet("CWinMgrGlbls","ideal_refresh_tS\0last_refresh_tS\0",
	      &guest.winmgr_ideal_refresh_tS,2,"winmgr");
}

U0 GuestMouseAxis(I64 off,I64 value,Bool text)
{//WinQueIPMsgs reads both the current and pre-snap mouse coordinates.
  GuestStore64(mem+guest.ms_pos+off,value);
  GuestStore64(mem+guest.ms_presnap+off,value);
  if (text) GuestStore64(mem+guest.ms_pos_text+off,value/8);
}

U0 GuestMouseXY(I64 x,I64 y)
{
  GuestMouseAxis(of_d3.x,ClampI64(x,0,639),TRUE);
  GuestMouseAxis(of_d3.y,ClampI64(y,0,479),TRUE);
}
