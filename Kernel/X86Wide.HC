U64 X86DivHigh(U64 high,U64 low,U64 divisor)
{//Unsigned 128/64 division. Caller has checked 0<high<divisor.
  U64 quot,rem=high,carry;
  I64 i;
  if (divisor<=0x100000000) {
    rem=high<<32|low>>32;
    quot=rem/divisor;
    rem=(rem%divisor)<<32|low.u32[0];
    return quot<<32|rem/divisor;
  }
  for (i=0;i<64;i++) {
    carry=rem>>63;rem=rem<<1|low>>63;
    carry|=rem>=divisor;
    rem-=divisor&-carry;low=low<<1|carry;
  }
  return low;
}
