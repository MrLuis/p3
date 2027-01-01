unit level;

interface

const
  {$if Lvl >= 3}
  Deep = 'deep';
  {$else}
  Deep = 'shallow';
  {$endif}

implementation

end.
