unit word;
{$H+}
interface
function Shout(const s: string): string;
implementation
function Shout(const s: string): string;
begin
  result := s + '!';
end;
end.
