//Browser services used by the machine. Addresses are linear WASM pointers.
import U0 __host_log(U8 *fmt,I64 count,I64 *args);

U0 HemuLog(U8 *fmt,...)
{//The host console receives the format and this core's argument list.
  __host_log(fmt,argc,argv);
}

import U0 __snap_load(U8 *ram);
import U0 __present(U8 *fb,I64 w,I64 h);
import Bool __capture_lock();
import U0 __capture_unlock();
import U0 __host_palette(I64 index,I64 rgb24);
import U0 __host_disk(I64 lba,I64 count,U8 *buf);
import U0 __host_disk_wr(I64 lba,I64 count,U8 *buf);
import I64 __host_msx();
import I64 __host_msy();
import I64 __host_msb();
import I64 __host_wheel();
import I64 __host_key(); //Negative when the keyboard queue is empty.
import I64 __host_ns();
import I64 __host_budget();
import I64 __host_time(I64 cmos_reg); //-1: packed local calendar.
import U0 __host_snd(F64 hz,U64 ns);

//The HolyC JIT emits blocks. The host installs them into WebAssembly tables.
import I64 __jit_state(U64 *regs,U64 *flags,U64 *pc);
import U0 __jit_x87(F64 *x87regs,I64 *x87top,U64 *x87sw);
import U0 __jit_seg(U64 *fsb,U64 *gsb,U64 *tscp,U64 *x87cw,U64 *xlo,
      U64 *xhi);
import U0 __jit_slots(U8 *slots,Bool *fast,U8 *gate);
import I64 __jit_compile(U64 at);
import I64 __jit_dispatch(I64 budget);
import I64 __ap_run(U64 at,I64 budget);

import Bool __bus_poll();
import Bool __bus_lock();
import U0 __bus_unlock();
