{ What the values of -d and of the project's "defines" are in $IF. }
program app;

uses level;

{ not a macro: a name in code stays a name, also with macros on }
{$macro on}
const
  Lvl = 77;
  {$define Own := 5}

{$if defined(FPC) and (FPC_FULLVERSION >= 30301)}
  Version = 'new';
{$elseif defined(FPC)}
  Version = 'old';
{$else}
  Version = 'none';
{$endif}

begin
  writeln('version ', Version);
  writeln('level ', Deep, ' ', Lvl, ' ', Own);
  {$if Title = 'a, b=c'} writeln('title'); {$endif}
  {$if Alias = Lvl} writeln('alias'); {$endif}
  {$if Empty = ''} writeln('empty'); {$endif}
  {$ifdef Plain} writeln('plain'); {$endif}
  {$undef Lvl}
  {$ifndef LVL} writeln('undefined'); {$endif}
  {$define Lvl := 9}
  {$if Lvl = 9} writeln('macro'); {$endif}
end.
