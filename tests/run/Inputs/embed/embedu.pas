{ A unit whose constants are files: named next to this source. }
unit embedu;
{$H+}
interface
const
  Logo = Embed('logo.bin');
  Head: array[0..3] of Byte = Embed('logo.bin', 4);
  Schema: AnsiString = Embed('schema.sql');
static assert(SizeOf(Logo) = 12, 'the logo changed size');
implementation
end.
