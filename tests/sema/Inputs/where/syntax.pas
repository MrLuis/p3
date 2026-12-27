program syntax;
type
  TA = class
  end;
  generic TNone<T: > = class
    Item: T;
  end;
  generic TBad<T: 5; U: class> = class
    Item: T;
  end;
  generic TNotName<T: class, 6>=class
    Item: T;
  end;
  generic TTrailing<T: class;> = class
    Item: T;
  end;
  generic TOpen<T: class = class
    Item: T;
  end;
begin
end.
