program main;
{ ParamStr(1) picks how p is allocated. memchk then does checked pointer
  arithmetic on it, which stops the program if the block was not recorded. }
{$H+}
uses memchk;
var p: PInt; c: string;
begin
  c := ParamStr(1);
  if c = 'default' then GetMem(p, 16)
  else if c = 'off' then begin {$memtracking off} GetMem(p, 16); {$memtracking default} end
  else if c = 'on' then begin {$memtracking on} GetMem(p, 16); {$memtracking default} end
  else if c = 'tracked-realloc-off' then
  begin {$memtracking on} GetMem(p, 16); {$memtracking off} ReallocMem(p, 32); {$memtracking default} end
  else if c = 'untracked-realloc-on' then
  begin {$memtracking off} GetMem(p, 16); {$memtracking on} ReallocMem(p, 32); {$memtracking default} end
  else if c = 'nil-realloc-on' then
  begin p := nil; {$memtracking on} ReallocMem(p, 16); {$memtracking default} end
  else if c = 'nil-realloc-off' then
  begin p := nil; {$memtracking off} ReallocMem(p, 16); {$memtracking default} end
  else if c = 'push' then
  begin {$push}{$memtracking off} {$push}{$memtracking on} {$pop} GetMem(p, 16); {$pop} end
  else if c = 'after-pop' then
  begin {$push}{$memtracking off} {$pop} GetMem(p, 16); end;
  Check(c, p);
end.
