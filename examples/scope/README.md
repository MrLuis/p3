# scope

`borrowed` and `scope` parameters (objfpc). Build and run from this directory:

```
../../p3 && bin/scope
```

```
prices: sum=71 largest=30 even=4
counts: sum=13 largest=8 even=2
```

`ForEach` and `CountIf` take their callback as `const scope`: it is only called
during the call, so the lambdas in `Report`, which use `Sum` and `Largest`,
run on `Report`'s stack frame. Without `scope`, a lambda passed for a
`reference to` parameter is a closure and `Report`'s frame would be allocated
on the heap (`--emit-llvm` shows no `__pas_frame_new` here).

`borrowed S: TSeries` says the object is only used during the call. Copying it
to a local variable is fine; storing it in a global or field, returning it, or
using it in a closure that is kept is a compile error. The mistakes are listed
in the comments at the end of `Report`.
