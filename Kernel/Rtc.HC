I64 rtc_idx;
U64 rtc_time;

U64 RtcRead(I64 idx)
{//A read of seconds latches all seven calendar fields.
  if (!idx || !rtc_time) rtc_time=__host_time(-1);
  if (idx==0x0B) return 6; //24-hour binary calendar.
  if (idx>=7 && idx<=9) idx-=3;
  else if (idx>=0 && idx<=6 && !(idx&1)) idx/=2;
  else return 0;
  return rtc_time>>(idx*8)&255;
}
