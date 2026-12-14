program errors;
const
  N = 4;
static assert(N * 2 = 9, 'N doubled is not 9');
static assert(N < 0);
static assert(N);
static assert(N = 4, N);
static assert(Later = 1);
var
  V: integer;
static assert(V = 1, 'a variable is not constant');
const
  Later = 1;

procedure P;
const
  K = 7;
static assert(K = 8, 'inside a routine');
begin
end;

const
  S = 'abc';
  Typed: string = 'abc';
static assert(Length(S) = 4, 'x');
static assert(S > 'abd', S);
static assert(Length(Typed) = 3);
static assert(Typed = 'abc');

begin
end.
