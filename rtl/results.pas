{ SPDX-License-Identifier: Apache-2.0 WITH LLVM-exception }
{ p3's Results: TResult<T, E> and TOption<T>, the values of a call that may
  fail, as unions to take apart with `case` (which must handle both
  variants) or to propagate with the postfix `?` operator:

    function ParsePort(const S: string): TResult<Word, string>;
    begin
      var n := ParseInt(S)?;   // returns the Err of ParseInt early
      Result := Ok(Word(n));
    end;

  `?` works on any union of this shape: Ok(Value) and Err(Error) (in a
  function that returns an Err of the same type), or Some(Value) and None.
  Needs --mode=objfpc. }
unit results;

interface

{$IFNDEF P3_OBJFPC}
uses results_needs_mode_objfpc;
{$ELSE}

type
  { A value, or the error that kept it from being made. }
  generic TResult<T, E> = union
    Ok(Value: T);
    Err(Error: E);
  end;

  { A value, or none. }
  generic TOption<T> = union
    Some(Value: T);
    None;
  end;

{$ENDIF}

implementation

end.
