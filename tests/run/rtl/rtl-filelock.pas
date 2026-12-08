{ Classes: TFileStream's share modes, in what Windows (which enforces them)
  and Linux and macOS (advisory locks) have in common: openers that ask for
  a lock. Run in its own directory: it creates files.
  RUN: rm -rf %t && mkdir -p %t && %p3 --mode=objfpc %s -o %t/a
  RUN: cd %t && ./a > out && diff %S/rtl-filelock.expected out
  RUN: %p3 --mode=objfpc -O2 %s -o %t/a2
  RUN: cd %t && ./a2 > out2 && diff %S/rtl-filelock.expected out2
}
program rtlfilelock;
{$mode objfpc}{$H+}
uses sysutils, classes;

procedure Try_(const what: string; mode: word);
var
  f: TFileStream;
begin
  try
    f := TFileStream.Create('data', mode);
    writeln('  ', what, ': opened, ', f.Size, ' bytes');
    f.Free;
  except
    on e: EFOpenError do
      writeln('  ', what, ': EFOpenError');
    on e: EFCreateError do
      writeln('  ', what, ': EFCreateError');
  end;
end;

function Hold(const what: string; mode: word): TFileStream;
begin
  writeln(what);
  Result := TFileStream.Create('data', mode);
end;

var
  f, g: TFileStream;
  word4: longint;
begin
  f := TFileStream.Create('data', fmCreate);
  word4 := 1234;
  f.WriteBuffer(word4, 4);
  f.Free;

  f := Hold('two openers with no share mode', fmOpenRead);
  Try_('again', fmOpenRead);
  Try_('writing', fmOpenReadWrite);
  f.Free;

  f := Hold('held fmShareExclusive', fmOpenRead or fmShareExclusive);
  Try_('Exclusive', fmOpenRead or fmShareExclusive);
  Try_('DenyWrite', fmOpenRead or fmShareDenyWrite);
  Try_('create, Exclusive', fmCreate or fmShareExclusive);
  Try_('create, DenyWrite', fmCreate or fmShareDenyWrite);
  writeln('  not truncated: ', f.Size);
  f.Free;

  f := Hold('held fmShareDenyWrite', fmOpenRead or fmShareDenyWrite);
  g := TFileStream.Create('data', fmOpenRead or fmShareDenyWrite);
  writeln('  a second DenyWrite reader: opened');
  Try_('Exclusive', fmOpenRead or fmShareExclusive);
  Try_('create, Exclusive', fmCreate or fmShareExclusive);
  f.Free;
  Try_('Exclusive, one reader left', fmOpenRead or fmShareExclusive);
  g.Free;
  Try_('Exclusive, none left', fmOpenRead or fmShareExclusive);

  f := Hold('held fmShareDenyWrite by a reader', fmOpenRead or fmShareDenyWrite);
  Try_('a DenyWrite writer', fmOpenWrite or fmShareDenyWrite);
  Try_('create, DenyWrite', fmCreate or fmShareDenyWrite);
  writeln('  not truncated: ', f.Size);
  f.Free;

  f := Hold('held fmShareDenyWrite by a writer', fmOpenReadWrite or fmShareDenyWrite);
  Try_('a second DenyWrite writer', fmOpenReadWrite or fmShareDenyWrite);
  Try_('a DenyWrite reader', fmOpenRead or fmShareDenyWrite);
  f.Free;
  Try_('a DenyWrite writer, free', fmOpenWrite or fmShareDenyWrite);

  Try_('create, Exclusive, free', fmCreate or fmShareExclusive);
  f := TFileStream.Create('new', fmCreate or fmShareDenyWrite);
  writeln('a new file with a lock: ', f.Size, ' ', f.Write(word4, 4), ' ', f.Size);
  f.Free;
end.
