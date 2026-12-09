//HEMU on an x86-64 Linux: the processor runs TempleOS itself, through KVM,
//from the capture beside this program (RAM.BIN, Regs.TXT, Disk.BIN). Linux
//has the PIC, the PIT and the APICs. HolyC supplies the remaining devices.
//This host connects them to KVM, Wayland and ALSA. See make_hemu.

#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <stdarg.h>
#include <errno.h>
#include <unistd.h>
#include <fcntl.h>
#include <time.h>
#include <poll.h>
#include <pthread.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/socket.h>
#include <sys/eventfd.h>
#include <sys/un.h>
#include <linux/kvm.h>
#include <alsa/asoundlib.h>

typedef void U0;
typedef unsigned char U8;
typedef unsigned short U16;
typedef unsigned int U32;
typedef int I32;
typedef unsigned long U64;
typedef long I64;
typedef double F64;
typedef bool Bool;

#define TRUE		1
#define FALSE		0
#define NS_SEC		1000000000
#define PIT_FREQ	1193182
#define MMIO_HPET	0xFED00000
#define SCRN_W		640
#define SCRN_H		480
#define PLANE_SIZE	(SCRN_W*SCRN_H/8)
#define BLK_SIZE	512
#define MemCpy		memcpy
#define MemSet		memset
#define CORES_NUM	16

char **args,*tst; //tst is the play check's directory, from -t.
U8 *mem,*dsk; //The guest's RAM and its disk C.
I64 mem_size,dsk_size;
I32 kvm,vm,core_fd[CORES_NUM];
struct kvm_run *core_run[CORES_NUM];
pthread_mutex_t dev_lock=PTHREAD_MUTEX_INITIALIZER;

I32 wl,scrn_evt, //The compositor's socket. A finished frame wakes scrn_evt.
	tst_keys=-1;
U32 wl_id=2, //The next object's id. The display is 1.
	wl_reg,wl_cb,wl_comp,wl_shm,wl_seat,wl_base,wl_view,wl_frac,
	wl_surf,wl_xsurf,wl_top,wl_port,wl_scale,wl_ptr,wl_kbd,wl_pool,wl_buf,
	*buf,pal[16];
I64 win_w=SCRN_W,win_h=SCRN_H,win_scale=120, //The compositor's units.
	buf_w,buf_h,zoom,off_x,off_y,ms_z;
U64 scrn[SCRN_W*SCRN_H/8]; //The last frame, a color a byte.

//evdev's keys 96 to 111, each sent after 0xE0.
U8 kbd_ext[16]={0x1C,0x1D,0x35,0x37,0x38,0,0x47,0x48,
	0x49,0x4B,0x4D,0x4F,0x50,0x51,0x52,0x53};
U8 *AtaBuffer(I64 lba,I64 cnt,Bool)
{//The private mapping is the native ATA transfer buffer.
  if (lba<0 || lba>dsk_size/BLK_SIZE-cnt) return NULL;
  return dsk+lba*BLK_SIZE;
}

U0 __host_disk_wr(I64,I64,U8 *)
{//The transfer already wrote the mapped sectors.
}

#include "../Kernel/Ata.HC"
U64 kbd_down[2]; //A bit a key that is held.
I64 ms_wheel;
Bool tst_frame;

class CWlGlbl
{public:
  const char *name;
  U32 ver,*id;
} wl_glbls[6]={{"wl_compositor",4,&wl_comp},{"wl_shm",1,&wl_shm},
	{"wl_seat",1,&wl_seat},{"xdg_wm_base",1,&wl_base},
	{"wp_viewporter",1,&wl_view},
	{"wp_fractional_scale_manager_v1",1,&wl_frac}};

U0 Die(const char *st)
{
  perror(st);
  exit(1);
}

I64 Ns()
{//Nanoseconds on a clock that never steps.
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC,&ts);
  return ts.tv_sec*NS_SEC+ts.tv_nsec;
}

U0 Rst()
{//A reset is the capture again. main went to HEMU's directory. It ends a
//play check's run.
  if (tst)
    exit(2);
  execv("HEMU",args);
  Die("HEMU");
}

U8 *FileMap(const char *name,I64 *_size)
{//A private copy of a file: what the guest writes ends with HEMU.
  struct stat st;
  I32 fd=open(name,O_RDONLY|O_CLOEXEC);
  U8 *res;
  if (fd<0 || fstat(fd,&st)<0)
    Die(name);
  res=(U8 *)mmap(NULL,st.st_size,PROT_READ|PROT_WRITE,
	MAP_PRIVATE|MAP_NORESERVE,fd,0);
  if (res==MAP_FAILED)
    Die(name);
  close(fd);
  *_size=st.st_size;
  return res;
}

//Guest words can start at any byte, including unaligned symbol records.
template<class T> T GuestLoad(U8 *p)
{
  T value;
  memcpy(&value,p,sizeof(value));
  return value;
}
#define GuestLoad64 GuestLoad<U64>
#define GuestLoad32 GuestLoad<U32>
U0 GuestStore64(U8 *p,I64 value) {memcpy(p,&value,sizeof(value));}

I64 ClampI64(I64 v,I64 lo,I64 hi)
{
  return v<lo?lo:v>hi?hi:v;
}

#define GUEST_CHAR const char
#define RAM_SIZE ((U64)mem_size)
#define class struct
#include "../Kernel/GuestFind.HC"
#undef class

U0 Irq(I64 num)
{//One edge on a line of the PIC.
  struct kvm_irq_level l;
  l.irq=num;
  l.level=1;
  ioctl(vm,KVM_IRQ_LINE,&l);
  l.level=0;
  ioctl(vm,KVM_IRQ_LINE,&l);
}

U0 Wl(U32 obj,U32 op,const char *fmt,...)
{//A request to the compositor: u is 32 bits, s a string, f a file.
  U32 msg[32],n=2,len;
  I32 fd=-1;
  char *st,ctl[CMSG_SPACE(sizeof(I32))];
  struct iovec io;
  struct msghdr hdr;
  struct cmsghdr *c;
  va_list ap;
  va_start(ap,fmt);
  for (;*fmt;fmt++)
    if (*fmt=='u')
      msg[n++]=va_arg(ap,U32);
    else if (*fmt=='s') {
      st=va_arg(ap,char *);
      len=strlen(st)+1;
      msg[n++]=len;
      msg[n+(len-1)/4]=0;
      memcpy(msg+n,st,len);
      n+=(len+3)/4;
    } else
      fd=va_arg(ap,I32);
  va_end(ap);
  msg[0]=obj;
  msg[1]=n*4<<16|op;
  memset(&hdr,0,sizeof(hdr));
  io.iov_base=msg;
  io.iov_len=n*4;
  hdr.msg_iov=&io;
  hdr.msg_iovlen=1;
  if (fd>=0) {
    hdr.msg_control=ctl;
    hdr.msg_controllen=sizeof(ctl);
    c=CMSG_FIRSTHDR(&hdr);
    c->cmsg_level=SOL_SOCKET;
    c->cmsg_type=SCM_RIGHTS;
    c->cmsg_len=CMSG_LEN(sizeof(I32));
    memcpy(CMSG_DATA(c),&fd,sizeof(I32));
  }
  if (sendmsg(wl,&hdr,MSG_NOSIGNAL)<0)
    exit(0);
}

U0 ScrnDraw()
{//The last frame to the window, each pixel a zoom by zoom square.
  I64 x,y,i;
  U32 *dst,c;
  U8 *src=(U8 *)scrn;
  if (!buf)
    return;
  for (y=0;y<SCRN_H;y++) {
    dst=buf+(off_y+y*zoom)*buf_w+off_x;
    for (x=0;x<SCRN_W;x++) {
      c=pal[*src++];
      for (i=0;i<zoom;i++)
	*dst++=c;
    }
    dst-=SCRN_W*zoom;
    for (i=1;i<zoom;i++)
      memcpy(dst+i*buf_w,dst,SCRN_W*zoom*4);
  }
  Wl(wl_surf,1,"uuu",wl_buf,0,0); //attach
  Wl(wl_surf,9,"uuuu",0,0,buf_w,buf_h); //damage_buffer
  Wl(wl_surf,6,""); //commit
}

U0 WinSize()
{//A buffer of the window's size in the monitor's own pixels, the screen
//in its middle at the largest whole zoom that fits. A window too small
//for one gets the screen alone, and the compositor shrinks it.
  I64 w=(win_w*win_scale+60)/120,h=(win_h*win_scale+60)/120;
  I32 fd;
  if (w<SCRN_W || h<SCRN_H) {
    w=SCRN_W;
    h=SCRN_H;
  }
  if (w!=buf_w || h!=buf_h) {
    if (buf) {
      Wl(wl_buf,0,""); //destroy
      Wl(wl_pool,1,""); //destroy
      munmap(buf,buf_w*buf_h*4);
    }
    buf_w=w;
    buf_h=h;
    fd=memfd_create("HEMU",MFD_CLOEXEC);
    if (fd<0 || ftruncate(fd,w*h*4)<0)
      Die("memfd");
    buf=(U32 *)mmap(NULL,w*h*4,PROT_READ|PROT_WRITE,MAP_SHARED,fd,0);
    Wl(wl_shm,0,"ufu",wl_pool=wl_id++,fd,w*h*4); //create_pool
    close(fd);
    //create_buffer, XRGB8888
    Wl(wl_pool,0,"uuuuuu",wl_buf=wl_id++,0,w,h,w*4,1);
    zoom=w/SCRN_W;
    if (h/SCRN_H<zoom)
      zoom=h/SCRN_H;
    off_x=(w-SCRN_W*zoom)/2;
    off_y=(h-SCRN_H*zoom)/2;
  }
  if (wl_port)
    Wl(wl_port,2,"uu",win_w,win_h); //set_destination
  ScrnDraw();
}

U0 WinNew()
{//The window, once the compositor has named what it offers.
  if (!wl_comp || !wl_shm || !wl_base) {
    fprintf(stderr,"HEMU: the compositor has no xdg-shell\n");
    exit(1);
  }
  Wl(wl_comp,0,"u",wl_surf=wl_id++); //create_surface
  Wl(wl_base,2,"uu",wl_xsurf=wl_id++,wl_surf); //get_xdg_surface
  Wl(wl_xsurf,1,"u",wl_top=wl_id++); //get_toplevel
  Wl(wl_top,2,"s","TempleOS"); //set_title
  Wl(wl_top,3,"s",tst?"HEMUTEST":"HEMU"); //set_app_id
  if (wl_view)
    Wl(wl_view,1,"uu",wl_port=wl_id++,wl_surf); //get_viewport
  if (wl_view && wl_frac) //get_fractional_scale
    Wl(wl_frac,1,"uu",wl_scale=wl_id++,wl_surf);
  Wl(wl_surf,6,""); //commit
}

#define KbdIrq Irq
#define KbdNow Ns
#include "../Kernel/Kbd.HC"

U0 KeySet(I64 key,Bool down)
{//An evdev key goes down or up. Up to F12 its number is its scan code.
//Shift, Ctrl, Alt and the locks do not repeat.
  I64 sc=key;
  if (96<=key && key<112)
    sc=0x100|kbd_ext[key-96];
  else if (key>88)
    return;
  if (!(sc&0xFF))
    return;
  if (down) {
    kbd_down[key>>6]|=1UL<<(key&63);

  } else {
    if (!(kbd_down[key>>6]>>(key&63)&1))
      return;
    kbd_down[key>>6]&=~(1UL<<(key&63));
    sc|=0x80;
  }
  if (kbd_qt-kbd_qh>62) return;
  if (sc&0x100) InjectKey(0xE0);
  InjectKey(sc&0xFF);
}

U0 MsSet(I32 x,I32 y)
{//The pointer, in 256ths of the compositor's units, is TempleOS's mouse.
  x=((I64)x*buf_w/win_w/256-off_x)/zoom;
  y=((I64)y*buf_h/win_h/256-off_y)/zoom;
  GuestMouseXY(x,y);
}

U0 WlEvt(U32 *m)
{//One event from the compositor.
  U32 obj=m[0],op=m[1]&0xFFFF;
  I64 i;
  if (obj==1 && !op) {//error
    fprintf(stderr,"HEMU: Wayland: %s\n",(char *)(m+5));
    exit(1);
  } else if (obj==wl_reg && !op) {//global: name,interface,version
    for (i=0;i<6;i++)
      if (!strcmp((char *)(m+4),wl_glbls[i].name)) //bind
	Wl(wl_reg,0,"usuu",m[2],wl_glbls[i].name,wl_glbls[i].ver,
	      *wl_glbls[i].id=wl_id++);
  } else if (obj==wl_cb)
    WinNew();
  else if (obj==wl_base)
    Wl(wl_base,3,"u",m[2]); //ping: pong
  else if (obj==wl_seat && !op && !tst) {//capabilities. A play check's
//keys and mouse are its own: focus going between its windows sends none.
    if (m[2]&1 && !wl_ptr)
      Wl(wl_seat,0,"u",wl_ptr=wl_id++); //get_pointer
    if (m[2]&2 && !wl_kbd)
      Wl(wl_seat,1,"u",wl_kbd=wl_id++); //get_keyboard
  } else if (obj==wl_top) {
    if (op==1) //close
      exit(0);
    if (!op && m[2] && m[3]) {//configure: width,height
      win_w=m[2];
      win_h=m[3];
    }
  } else if (obj==wl_xsurf) {//configure: serial
    Wl(wl_xsurf,4,"u",m[2]); //ack_configure
    WinSize();
  } else if (obj==wl_scale) {//preferred_scale, in 120ths
    win_scale=m[2];
    if (buf)
      WinSize();
  } else if (obj==wl_ptr) {
    if (!op) {//enter: serial,surface,x,y
      Wl(wl_ptr,0,"uuuu",m[2],0,0,0); //set_cursor: TempleOS draws its own
      MsSet(m[4],m[5]);
    } else if (op==2) //motion: time,x,y
      MsSet(m[3],m[4]);
    else if (op==3) {//button: serial,time,button,state
      if (m[4]==0x110)
	mem[guest.ms_lb]=m[5]!=0;
      else if (m[4]==0x111)
	mem[guest.ms_rb]=m[5]!=0;
    } else if (op==4 && !m[3]) {//axis: time,axis,value. A wheel's click
//is 15.0, 3840 in 1/256ths. A touchpad sends a little each frame.
      ms_wheel+=(I32)m[4];
      ms_z+=ms_wheel/3840;
      ms_wheel%=3840;
      GuestMouseAxis(of_d3.z,ms_z,FALSE);
    }
  } else if (obj==wl_kbd) {
    if (op==3) //key: serial,time,key,state
      KeySet(m[4],m[5]);
    else if (op==2) //leave: no key is held in a window without the keys
      for (i=1;i<112;i++)
	if (kbd_down[i>>6]>>(i&63)&1)
	  KeySet(i,FALSE);
  }
}

U0 TstKeys()
{//The play check's keys.fifo: lines of an evdev key and 1 or 0 for down or
//up, and F for the next frame in frame.ppm.
  static char in[256];
  static I64 n;
  char *ptr=in,*end;
  I64 key,len=read(tst_keys,in+n,sizeof(in)-1-n);
  if (len<=0)
    return;
  in[n+=len]=0;
  for (;(end=strchr(ptr,'\n'));ptr=end+1)
    if (*ptr=='F')
      tst_frame=TRUE;
    else {
      key=strtol(ptr,&ptr,10);
      KeySet(key,strtol(ptr,NULL,10));
    }
  memmove(in,ptr,n-=ptr-in);
}

U0 WinTask()
{//The window: the compositor's events, TempleOS's finished frames and the
//held key's repeats.
  U32 in[1024];
  I64 n=0,i,len,wait;
  U64 cnt;
  struct pollfd pfd[3];
  pfd[0].fd=wl;
  pfd[1].fd=scrn_evt;
  pfd[2].fd=tst_keys; //Poll leaves out -1.
  pfd[0].events=pfd[1].events=pfd[2].events=POLLIN;
  while (TRUE) {
    wait=-1; //Until the held key repeats.
    if (kbd_repeat_key && (wait=(kbd_repeat_ns-Ns())/1000000+1)<1)
      wait=1;
    poll(pfd,3,wait);
    pthread_mutex_lock(&dev_lock);
    KbdTick();
    if (pfd[2].revents)
      TstKeys();
    if (pfd[0].revents) {
      if ((len=read(wl,(U8 *)in+n,sizeof(in)-n))<=0)
	exit(0);
      n+=len;
      for (i=0;i+8<=n && i+(in[i/4+1]>>16)<=n;i+=in[i/4+1]>>16)
	WlEvt(in+i/4);
      memmove(in,(U8 *)in+i,n-=i);
    }
    pthread_mutex_unlock(&dev_lock);
    if (pfd[1].revents && read(scrn_evt,&cnt,8)>0)
      ScrnDraw();
  }
}

U0 FrameWrite()
{//The last frame as frame.ppm, for the play check.
  FILE *f=fopen("frame.tmp","w");
  U8 *src=(U8 *)scrn;
  I64 i;
  fprintf(f,"P6 640 480 255\n");
  for (i=0;i<SCRN_W*SCRN_H;i++,src++) {
    fputc(pal[*src]>>16,f);
    fputc(pal[*src]>>8,f);
    fputc(pal[*src],f);
  }
  fclose(f);
  rename("frame.tmp","frame.ppm");
  tst_frame=FALSE;
}

#include "../Kernel/VideoPlanes.HC"

U0 __host_palette(I64 i,I64 rgb)
{
  U64 cnt=1;
  pal[i]=rgb;
  write(scrn_evt,&cnt,8);
}

#include "../Kernel/Vga.HC"

I64 __host_time(I64)
{//Host local calendar, one byte per field. Sunday is zero in TempleOS.
  time_t t=time(NULL);
  struct tm cal;
  localtime_r(&t,&cal);
  return cal.tm_sec|cal.tm_min<<8|cal.tm_hour<<16|cal.tm_wday<<24|
        (I64)cal.tm_mday<<32|(I64)(cal.tm_mon+1)<<40|
        (I64)(cal.tm_year%100)<<48;
}

#include "../Kernel/Rtc.HC"
#include "../Kernel/Isa.HC"

U0 KvmDebug(U8 ch)
{
  if (tst) write(1,&ch,1);
}

#define Floor(x) ((I64)(x)) //The speaker phase is nonnegative.
#define KvmReset Rst
U0 KvmPresent();
#include "KvmDevices.HC"

U0 KvmPresent()
{
  U64 one=1;
  if (KvmVideo(scrn)) write(scrn_evt,&one,8);
  if (tst_frame) FrameWrite();
}

U0 *CoreTask(U0 *arg)
{//One of the guest's processors. It runs TempleOS until a port or the
//HPET needs an answer.
  I64 i=(I64)arg,n;
  struct kvm_run *run=core_run[i];
  U8 *data;
  U64 v;
  while (TRUE) {
    if (ioctl(core_fd[i],KVM_RUN,0)<0) {
      if (errno!=EINTR)
	Die("KVM_RUN");
      run->exit_reason=KVM_EXIT_INTR;
    }
    pthread_mutex_lock(&dev_lock);
    if (run->exit_reason==KVM_EXIT_IO) {
      data=(U8 *)run+run->io.data_offset;
      for (n=run->io.count;n--;data+=run->io.size)
	if (run->io.direction==KVM_EXIT_IO_OUT) {
	  v=0;memcpy(&v,data,run->io.size);
	  KvmPortOut(run->io.port,v,run->io.size);
	} else {
	  v=IsaIn(run->io.port,run->io.size);
	  memcpy(data,&v,run->io.size);
	}
    } else if (run->exit_reason==KVM_EXIT_MMIO) {
      if (!run->mmio.is_write) {
	v=KvmMmioRead(run->mmio.phys_addr);
	memcpy(run->mmio.data,&v,run->mmio.len);
      }
    } else if (run->exit_reason==KVM_EXIT_SHUTDOWN)
      Rst();
    else if (run->exit_reason!=KVM_EXIT_INTR) {
      fprintf(stderr,"HEMU: KVM exit %d\n",run->exit_reason);
      exit(1);
    }
    pthread_mutex_unlock(&dev_lock);
  }
}

U0 *SndTask(U0 *)
{//The PC speaker: a square wave at the rate of PIT channel 2 while port
//0x61 holds its gate and the speaker's bit. The kernel's PIT has both.
  snd_pcm_t *pcm;
  struct kvm_pit_state2 pit;
  U8 smp[SND_RATE/200];
  if (snd_pcm_open(&pcm,"default",SND_PCM_STREAM_PLAYBACK,0)<0 ||
	snd_pcm_set_params(pcm,SND_PCM_FORMAT_U8,SND_PCM_ACCESS_RW_INTERLEAVED,
	1,SND_RATE,1,20000)<0)
    return NULL;
  while (TRUE) {
    ioctl(vm,KVM_GET_PIT2,&pit);
    KvmSpeaker(smp,sizeof(smp),pit.channels[2].count,
	  pit.channels[2].gate && pit.flags&KVM_PIT_FLAGS_SPEAKER_DATA_ON);
    if (snd_pcm_writei(pcm,smp,sizeof(smp))<0)
      snd_pcm_prepare(pcm);
  }
}

U64 Reg(char *blk,const char *name,I64 n=0)
{//The nth hex number after name in a processor's part of the dump.
  char *ptr=strstr(blk,name);
  U64 res;
  if (!ptr) {
    fprintf(stderr,"HEMU: Regs.TXT has no %s\n",name);
    exit(1);
  }
  ptr+=strlen(name);
  do res=strtoul(ptr,&ptr,16);
  while (n--);
  return res;
}

U0 CoreNew(I64 i,char *blk,struct kvm_cpuid2 *id)
{//A processor as QEMU's "info registers" printed it when it was stopped.
  static const char *gprs[18]={"RAX=","RBX=","RCX=","RDX=","RSI=","RDI=",
	"RSP=","RBP=","R8 =","R9 =","R10=","R11=","R12=","R13=","R14=","R15=",
	"RIP=","RFL="},
	*segs[8]={"CS =","DS =","ES =","FS =","GS =","SS =","TR =","LDT="};
  struct kvm_regs regs;
  struct kvm_sregs sregs;
  struct kvm_segment *seg=&sregs.cs;
  struct kvm_fpu fpu;
  struct kvm_lapic_state lapic;
  struct kvm_mp_state mp;
  char name[8];
  I64 j;
  U64 f;
  if ((core_fd[i]=ioctl(vm,KVM_CREATE_VCPU,i))<0)
    Die("KVM_CREATE_VCPU");
  core_run[i]=(struct kvm_run *)mmap(NULL,
	ioctl(kvm,KVM_GET_VCPU_MMAP_SIZE,0),
	PROT_READ|PROT_WRITE,MAP_SHARED,core_fd[i],0);
  ioctl(core_fd[i],KVM_SET_CPUID2,id);
  for (j=0;j<18;j++)
    ((U64 *)&regs)[j]=Reg(blk,gprs[j]);
  ioctl(core_fd[i],KVM_SET_REGS,&regs);
  ioctl(core_fd[i],KVM_GET_SREGS,&sregs);
  for (j=0;j<8;j++) {//Selector, base, limit and the descriptor's flags.
    f=Reg(blk,segs[j],3);
    seg[j].selector=Reg(blk,segs[j]);
    seg[j].base=Reg(blk,segs[j],1);
    seg[j].limit=Reg(blk,segs[j],2);
    seg[j].type=f>>8&15;
    seg[j].s=f>>12&1;
    seg[j].dpl=f>>13&3;
    seg[j].present=f>>15&1;
    seg[j].avl=f>>20&1;
    seg[j].l=f>>21&1;
    seg[j].db=f>>22&1;
    seg[j].g=f>>23&1;
    seg[j].unusable=!seg[j].present;
  }
  sregs.gdt.base=Reg(blk,"GDT=");
  sregs.gdt.limit=Reg(blk,"GDT=",1);
  sregs.idt.base=Reg(blk,"IDT=");
  sregs.idt.limit=Reg(blk,"IDT=",1);
  sregs.cr0=Reg(blk,"CR0=");
  sregs.cr2=Reg(blk,"CR2=");
  sregs.cr3=Reg(blk,"CR3=");
  sregs.cr4=Reg(blk,"CR4=");
  sregs.efer=Reg(blk,"EFER=");
  if (ioctl(core_fd[i],KVM_SET_SREGS,&sregs)<0)
    Die("KVM_SET_SREGS");
  memset(&fpu,0,sizeof(fpu));
  fpu.fcw=Reg(blk,"FCW=");
  fpu.fsw=Reg(blk,"FSW=");
  fpu.ftwx=Reg(blk,"FTW=");
  fpu.mxcsr=Reg(blk,"MXCSR=");
  for (j=0;j<8;j++) {
    sprintf(name,"FPR%ld=",j);
    *(U64 *)fpu.fpr[j]=Reg(blk,name);
    *(U16 *)(fpu.fpr[j]+8)=Reg(blk,name,1);
  }
  for (j=0;j<16;j++) {
    sprintf(name,"XMM%02ld=",j);
    *(U64 *)(fpu.xmm[j]+8)=Reg(blk,name);
    *(U64 *)fpu.xmm[j]=Reg(blk,name,1);
  }
  ioctl(core_fd[i],KVM_SET_FPU,&fpu);
  //The APIC as MPAPICInit left it (Kernel/MultiProc.HC), and the PIC's
  //interrupts to core 0 through LINT0, as the BIOS wires them.
  ioctl(core_fd[i],KVM_GET_LAPIC,&lapic);
  *(U32 *)(lapic.regs+0xF0)=0x1FF;
  *(U32 *)(lapic.regs+0xD0)=i<<24;
  *(U32 *)(lapic.regs+0xE0)=0xFFFFFFFF;
  *(U32 *)(lapic.regs+0x350)=0x10000;
  if (!i)
    *(U32 *)(lapic.regs+0x350)=0x700;
  ioctl(core_fd[i],KVM_SET_LAPIC,&lapic);
  mp.mp_state=KVM_MP_STATE_RUNNABLE;
  if (Reg(blk,"HLT="))
    mp.mp_state=KVM_MP_STATE_HALTED;
  ioctl(core_fd[i],KVM_SET_MP_STATE,&mp);
}

U0 PcInit()
{//The PC: its RAM, and the PIC and PIT as TempleOS set them when it
//booted (IntInit1 in Kernel/KInts.HC, the keyboard's and the mouse's
//IRQs, SYS_TIMER0_PERIOD).
  struct kvm_userspace_memory_region rgn;
  struct kvm_pit_config pit_cfg;
  struct kvm_pit_state2 pit;
  struct kvm_irqchip pic;
  I64 i;
  kvm=open("/dev/kvm",O_RDWR|O_CLOEXEC);
  if ((vm=ioctl(kvm,KVM_CREATE_VM,0))<0)
    Die("/dev/kvm");
  ioctl(vm,KVM_SET_TSS_ADDR,0xFFFBD000);
  pit_cfg.flags=KVM_PIT_SPEAKER_DUMMY; //Port 0x61 is the kernel's too.
  if (ioctl(vm,KVM_CREATE_IRQCHIP,0)<0 || ioctl(vm,KVM_CREATE_PIT2,&pit_cfg)<0)
    Die("KVM_CREATE_IRQCHIP");
  memset(&rgn,0,sizeof(rgn));
  rgn.memory_size=mem_size;
  rgn.userspace_addr=(U64)mem;
  if (ioctl(vm,KVM_SET_USER_MEMORY_REGION,&rgn)<0)
    Die("KVM_SET_USER_MEMORY_REGION");
  for (i=0;i<2;i++) {
    pic.chip_id=i;
    ioctl(vm,KVM_GET_IRQCHIP,&pic);
    pic.chip.pic.irq_base=0x20+i*8;
    pic.chip.pic.imr=0xF8;
    if (i)
      pic.chip.pic.imr=0xEF;
    ioctl(vm,KVM_SET_IRQCHIP,&pic);
  }
  ioctl(vm,KVM_GET_PIT2,&pit);
  pit.channels[0].count=65536*182/10/1000;
  pit.channels[0].mode=2;
  pit.channels[0].rw_mode=3;
  ioctl(vm,KVM_SET_PIT2,&pit);
}

int main(int,char **argv)
{//HEMU, or HEMU -t DIR for the play check (TempleOS-Web's
//Demo/Games/Test/Kvm.mjs): app id HEMUTEST, no sound, port 0xE9 to stdout.
  char path[4096],*regs,*blk;
  struct sockaddr_un addr;
  struct kvm_cpuid2 *id;
  pthread_t task;
  I64 i,n=0,size;
  args=argv;
  if (argv[1] && !strcmp(argv[1],"-t") && argv[2]) {//A play check's run: its
//capture, a disk with the game on it and keys.fifo in DIR, from /.
    if (chdir(tst=argv[2])<0 ||
	  (tst_keys=open("keys.fifo",O_RDWR|O_NONBLOCK|O_CLOEXEC))<0)
      Die(tst);
  } else if ((i=readlink("/proc/self/exe",path,sizeof(path)-1))>0) {
    path[i]=0;
    *strrchr(path,'/')=0;
    chdir(path);
  }
  mem=FileMap("RAM.BIN",&mem_size);
  dsk=FileMap("Disk.BIN",&dsk_size);
  regs=(char *)FileMap("Regs.TXT",&size);
  regs=strndup(regs,size); //With the zero that ends a text.
  PcInit();
  id=(struct kvm_cpuid2 *)calloc(1,sizeof(*id)+
	128*sizeof(struct kvm_cpuid_entry2));
  id->nent=128;
  ioctl(kvm,KVM_GET_SUPPORTED_CPUID,id);
  for (blk=regs;(blk=strstr(blk,"CPU#")) && n<CORES_NUM;blk++)
    CoreNew(n++,blk,id);
  scrn_evt=eventfd(0,EFD_CLOEXEC);
  if (!KvmDevicesInit(Reg(regs,"FS =",1))) {
    fprintf(stderr,"HEMU: missing TempleOS device symbols\n");
    return 1;
  }
  addr.sun_family=AF_UNIX;
  snprintf(addr.sun_path,sizeof(addr.sun_path),"%s/%s",
	getenv("XDG_RUNTIME_DIR"),getenv("WAYLAND_DISPLAY"));
  wl=socket(AF_UNIX,SOCK_STREAM|SOCK_CLOEXEC,0);
  if (connect(wl,(struct sockaddr *)&addr,sizeof(addr))<0)
    Die("Wayland");
  Wl(1,1,"u",wl_reg=wl_id++); //get_registry
  Wl(1,0,"u",wl_cb=wl_id++); //sync
  for (i=0;i<n;i++)
    pthread_create(&task,NULL,&CoreTask,(U0 *)i);
  if (!tst)
    pthread_create(&task,NULL,&SndTask,NULL);
  WinTask();
}
