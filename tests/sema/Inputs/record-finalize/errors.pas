program errors;
{$modeswitch advancedrecords}
type
  TR = record
    class operator Finalize(var r: TR);
  end;
  TByValue = record
    class operator Finalize(r: TByValue);
  end;
  TByOut = record
    class operator Finalize(out r: TByOut);
  end;
  TOther = record
    class operator Finalize(var r: TR);
  end;
  TResult = record
    class operator Finalize(var r: TResult): integer;
  end;
  TTwice = record
    class operator Finalize(var r: TTwice);
    class operator Finalize(var s: TTwice); overload;
  end;
  TVariant = record
    case boolean of
      true: (r: TR);
      false: (i: integer);
  end;
  TFiles = file of TR;
  TAddRefConst = record
    class operator AddRef(const r: TAddRefConst);
  end;
  TCopyByValue = record
    class operator Copy(src: TCopyByValue; var dst: TCopyByValue);
  end;
  TCopyOne = record
    class operator Copy(var dst: TCopyOne);
  end;
  TCopySwapped = record
    class operator Copy(var dst: TCopySwapped; constref src: TCopySwapped);
  end;
  TAddRefTwice = record
    class operator AddRef(var r: TAddRefTwice);
    class operator AddRef(var s: TAddRefTwice); overload;
  end;
  TSame = record
    class operator :=(const v: TSame): TSame;
  end;
class operator TR.Finalize(var r: TR);
begin
end;
begin
end.
