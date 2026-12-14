{ p3's SysUtils: the heap as Free Pascal reports it (GetHeapStatus,
  GetFPCHeapStatus, MemSize, AllocMem). Only relative values are shown (the
  sizes differ between allocators). Output identical to Free Pascal 3.2.2's
  (fpc -Mobjfpc -Sh-).
  RUN: %p3 --mode=objfpc %s -o %t
  RUN: %t | diff - %S/rtl-heapstats.expected
  RUN: %p3 --mode=objfpc -O2 %s -o %t.fast
  RUN: %t.fast | diff - %S/rtl-heapstats.expected
}
{$heapstats on}
program rtlheapstats;
uses sysutils;
type PRec = ^TRec; TRec = record a, b: int64; end;
var h0, h1, h2: TFPCHeapStatus; p: pointer; r: PRec; o: TObject; q: pointer;
begin
  h0 := GetFPCHeapStatus;
  GetMem(p, 1000);
  h1 := GetFPCHeapStatus;
  writeln('getmem: used rose by >=1000: ', h1.CurrHeapUsed - h0.CurrHeapUsed >= 1000, ' MemSize>=1000: ', MemSize(p) >= 1000);
  FreeMem(p);
  h2 := GetFPCHeapStatus;
  writeln('freed: back to baseline: ', h2.CurrHeapUsed = h0.CurrHeapUsed, ' peak kept: ', h2.MaxHeapUsed >= h1.CurrHeapUsed);
  new(r); h1 := GetFPCHeapStatus; writeln('new: ', h1.CurrHeapUsed > h0.CurrHeapUsed); dispose(r);
  o := TObject.Create; h1 := GetFPCHeapStatus; writeln('object: ', h1.CurrHeapUsed > h0.CurrHeapUsed); o.Free;
  h2 := GetFPCHeapStatus; writeln('object freed: ', h2.CurrHeapUsed = h0.CurrHeapUsed);
  q := AllocMem(64); writeln('allocmem: ', PChar(q)^ = #0, ' ', MemSize(q) >= 64); 
  GetMem(p, 10); ReallocMem(p, 5000); h1 := GetFPCHeapStatus; writeln('realloc: ', h1.CurrHeapUsed - h0.CurrHeapUsed >= 5000);
  FreeMem(p); FreeMem(q);
  h2 := GetFPCHeapStatus; writeln('all freed: ', h2.CurrHeapUsed = h0.CurrHeapUsed);
  writeln(GetHeapStatus.TotalAllocated = h2.CurrHeapUsed);
end.
