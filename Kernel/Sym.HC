U64 GuestLoad64(U64 *p) {return *p;}
U32 GuestLoad32(U32 *p) {return *p;}
U0 GuestStore64(I64 *p,I64 value) {*p=value;}

#define GUEST_CHAR U8
#include "GuestFind"

U64 GuestCallRet(U64 fun,U64 callee,I64 len)
{//Where fun goes on after its first direct call to callee, 0 if within len
//bytes it makes none.
  U64 a;
  if (!fun || !callee || len<=0 || !GuestRange(fun,5)) return 0;
  len=MinI64(len,mem_size-fun-4);
  for (a=fun;a<fun+len;a++)
    if (mem[a]==0xE8 &&
	  (a+5+*(mem+a+1)(I32*))&0xFFFFFFFF==callee)
      return a+5;
  return 0;
}

class CGuestDC:CGrLineDC
{
  I64 flags,win_task,body,depth_buf;
} of_dc;
class CGuestTask:CGrLineWin
{
  I64 task_flags,next_task,win_z_num,rand_seed;
} of_task;

Bool GuestRasterFind()
{
  return GuestMembersGet("CDC","width\0height\0width_internal\0color\0bkcolor\0dither_probability_u16\0"
	"cur_x\0cur_y\0collision_cnt\0nearest_dist\0min_x\0min_y\0max_x\0max_y\0"
	"flags\0win_task\0body\0depth_buf\0",of_dc.size,sizeof(of_dc)/8) &&
	GuestMembersGet("CTask","pix_left\0pix_top\0pix_right\0pix_bottom\0scroll_x\0scroll_y\0scroll_z\0"
	      "task_flags\0next_task\0win_z_num\0rand_seed\0",of_task.lo,sizeof(of_task)/8);
}
