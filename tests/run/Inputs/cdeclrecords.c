// The C side of ../cdecl-records.pas.
typedef struct { float x, y; } V2;
typedef struct { unsigned char r, g, b, a; } Col;
typedef struct { long long a, b; } L2;
typedef struct { double a, b, c; } D3;
typedef struct { int a; float b; } IF;
typedef struct { void *p; int a, b; } PII;
typedef struct { unsigned char a, b, c; } B3;

double cr_v2(V2 v, int k) { return v.x + 10 * v.y + 1000 * k; }
double cr_col(Col v, int k) { return v.r + 10 * v.g + 100 * v.b + 1000 * v.a + 10000 * k; }
double cr_l2(L2 v, int k) { return v.a + 10 * v.b + 1000 * k; }
double cr_d3(D3 v, int k) { return v.a + 10 * v.b + 100 * v.c + 1000 * k; }
double cr_if(IF v, int k) { return v.a + 10 * v.b + 1000 * k; }
double cr_b3(B3 v, int k) { return v.a + 10 * v.b + 100 * v.c + 1000 * k; }

// more integer registers than there are (the last ones go to memory)
double cr_many(float f, L2 a, double d, L2 b, int i, L2 c, PII p, V2 v, PII q) {
  return f + 2 * a.a + 3 * a.b + 4 * d + 5 * b.a + 6 * b.b + 7 * i + 8 * c.a + 9 * c.b +
         10 * p.a + 11 * p.b + 12 * v.x + 13 * v.y + 14 * q.a + 15 * q.b + (p.p == q.p);
}

// C calls what a field of a record of callbacks points to (the code is the
// first pointer of a procedural value)
double cr_back(void **F) {
  V2 v = {1, 2};
  Col c = {1, 2, 3, 4};
  L2 l = {3, 4};
  D3 d = {5, 6, 7};
  IF i = {8, 9};
  B3 b = {1, 2, 3};
  PII p = {0, 5, 6}, q = {0, 9, 10};
  return ((double (*)(V2, int))F[0])(v, 1) + ((double (*)(Col, int))F[2])(c, 2) +
         ((double (*)(L2, int))F[4])(l, 3) + ((double (*)(D3, int))F[6])(d, 4) +
         ((double (*)(IF, int))F[8])(i, 5) + ((double (*)(B3, int))F[10])(b, 6) +
         ((double (*)(float, L2, double, L2, int, L2, PII, V2, PII))F[12])(1, l, 2, l, 3, l, p, v, q);
}
