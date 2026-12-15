/* Generated for tests/run/cstructs.pas: C functions taking and returning structs by value. */
#include <stdbool.h>
#include <stdint.h>

typedef struct {
  float x;
  float y;
} V2;
typedef struct {
  float x;
  float y;
  float z;
} V3;
typedef struct {
  float x;
  float y;
  float z;
  float w;
} V4;
typedef struct {
  unsigned char r;
  unsigned char g;
  unsigned char b;
  unsigned char a;
} Col;
typedef struct {
  float x;
  float y;
  float w;
  float h;
} Rect;
typedef struct {
  float m[16];
} Mat;
typedef struct {
  unsigned id;
  int w;
  int h;
  int mip;
  int fmt;
} Tex;
typedef struct {
  void * data;
  int w;
  int h;
  int m;
  int f;
} Img;
typedef struct {
  float a;
  float b;
  float c;
  float d;
  float e;
  float f;
} Cam2;
typedef struct {
  bool hit;
  float dist;
  float p[3];
  float n[3];
} Coll;
typedef struct {
  int a;
  float b;
} IF;
typedef struct {
  double a;
  double b;
} D2;
typedef struct {
  long a;
  long b;
} L2;
typedef struct {
  float a;
} F1;
typedef struct {
  unsigned char c;
} C1;
typedef struct {
  short s;
} S1;
typedef struct {
  void * p;
  int a;
  int b;
} PII;
typedef struct {
  float a;
  float b;
  float c;
  float d;
  float e;
} F5;
typedef struct {
  char c;
  double d;
  short s;
} Mix3;
V2 V2_make(int s) { V2 t; t.x = (float)(s + 1); t.y = (float)(s + 2); return t; }
double V2_sum(V2 t) { return (double)t.x + (double)t.y; }
V2 V2_twice(V2 t) { t.x = (float)(t.x * 2); t.y = (float)(t.y * 2); return t; }
double V2_mix(float f, V2 x, double d, V2 y, int i, V2 z) { return f + V2_sum(x) * 10 + d * 100 + V2_sum(y) * 1000 + i * 10000 + V2_sum(z) * 100000; }
V3 V3_make(int s) { V3 t; t.x = (float)(s + 1); t.y = (float)(s + 2); t.z = (float)(s + 3); return t; }
double V3_sum(V3 t) { return (double)t.x + (double)t.y + (double)t.z; }
V3 V3_twice(V3 t) { t.x = (float)(t.x * 2); t.y = (float)(t.y * 2); t.z = (float)(t.z * 2); return t; }
double V3_mix(float f, V3 x, double d, V3 y, int i, V3 z) { return f + V3_sum(x) * 10 + d * 100 + V3_sum(y) * 1000 + i * 10000 + V3_sum(z) * 100000; }
V4 V4_make(int s) { V4 t; t.x = (float)(s + 1); t.y = (float)(s + 2); t.z = (float)(s + 3); t.w = (float)(s + 4); return t; }
double V4_sum(V4 t) { return (double)t.x + (double)t.y + (double)t.z + (double)t.w; }
V4 V4_twice(V4 t) { t.x = (float)(t.x * 2); t.y = (float)(t.y * 2); t.z = (float)(t.z * 2); t.w = (float)(t.w * 2); return t; }
double V4_mix(float f, V4 x, double d, V4 y, int i, V4 z) { return f + V4_sum(x) * 10 + d * 100 + V4_sum(y) * 1000 + i * 10000 + V4_sum(z) * 100000; }
Col Col_make(int s) { Col t; t.r = (unsigned char)(s + 1); t.g = (unsigned char)(s + 2); t.b = (unsigned char)(s + 3); t.a = (unsigned char)(s + 4); return t; }
double Col_sum(Col t) { return (double)t.r + (double)t.g + (double)t.b + (double)t.a; }
Col Col_twice(Col t) { t.r = (unsigned char)(t.r * 2); t.g = (unsigned char)(t.g * 2); t.b = (unsigned char)(t.b * 2); t.a = (unsigned char)(t.a * 2); return t; }
double Col_mix(float f, Col x, double d, Col y, int i, Col z) { return f + Col_sum(x) * 10 + d * 100 + Col_sum(y) * 1000 + i * 10000 + Col_sum(z) * 100000; }
Rect Rect_make(int s) { Rect t; t.x = (float)(s + 1); t.y = (float)(s + 2); t.w = (float)(s + 3); t.h = (float)(s + 4); return t; }
double Rect_sum(Rect t) { return (double)t.x + (double)t.y + (double)t.w + (double)t.h; }
Rect Rect_twice(Rect t) { t.x = (float)(t.x * 2); t.y = (float)(t.y * 2); t.w = (float)(t.w * 2); t.h = (float)(t.h * 2); return t; }
double Rect_mix(float f, Rect x, double d, Rect y, int i, Rect z) { return f + Rect_sum(x) * 10 + d * 100 + Rect_sum(y) * 1000 + i * 10000 + Rect_sum(z) * 100000; }
Mat Mat_make(int s) { Mat t; t.m[0] = (float)(s + 1); t.m[1] = (float)(s + 2); t.m[2] = (float)(s + 3); t.m[3] = (float)(s + 4); t.m[4] = (float)(s + 5); t.m[5] = (float)(s + 6); t.m[6] = (float)(s + 7); t.m[7] = (float)(s + 8); t.m[8] = (float)(s + 9); t.m[9] = (float)(s + 10); t.m[10] = (float)(s + 11); t.m[11] = (float)(s + 12); t.m[12] = (float)(s + 13); t.m[13] = (float)(s + 14); t.m[14] = (float)(s + 15); t.m[15] = (float)(s + 16); return t; }
double Mat_sum(Mat t) { return (double)t.m[0] + (double)t.m[1] + (double)t.m[2] + (double)t.m[3] + (double)t.m[4] + (double)t.m[5] + (double)t.m[6] + (double)t.m[7] + (double)t.m[8] + (double)t.m[9] + (double)t.m[10] + (double)t.m[11] + (double)t.m[12] + (double)t.m[13] + (double)t.m[14] + (double)t.m[15]; }
Mat Mat_twice(Mat t) { t.m[0] = (float)(t.m[0] * 2); t.m[1] = (float)(t.m[1] * 2); t.m[2] = (float)(t.m[2] * 2); t.m[3] = (float)(t.m[3] * 2); t.m[4] = (float)(t.m[4] * 2); t.m[5] = (float)(t.m[5] * 2); t.m[6] = (float)(t.m[6] * 2); t.m[7] = (float)(t.m[7] * 2); t.m[8] = (float)(t.m[8] * 2); t.m[9] = (float)(t.m[9] * 2); t.m[10] = (float)(t.m[10] * 2); t.m[11] = (float)(t.m[11] * 2); t.m[12] = (float)(t.m[12] * 2); t.m[13] = (float)(t.m[13] * 2); t.m[14] = (float)(t.m[14] * 2); t.m[15] = (float)(t.m[15] * 2); return t; }
double Mat_mix(float f, Mat x, double d, Mat y, int i, Mat z) { return f + Mat_sum(x) * 10 + d * 100 + Mat_sum(y) * 1000 + i * 10000 + Mat_sum(z) * 100000; }
Tex Tex_make(int s) { Tex t; t.id = (unsigned)(s + 1); t.w = (int)(s + 2); t.h = (int)(s + 3); t.mip = (int)(s + 4); t.fmt = (int)(s + 5); return t; }
double Tex_sum(Tex t) { return (double)t.id + (double)t.w + (double)t.h + (double)t.mip + (double)t.fmt; }
Tex Tex_twice(Tex t) { t.id = (unsigned)(t.id * 2); t.w = (int)(t.w * 2); t.h = (int)(t.h * 2); t.mip = (int)(t.mip * 2); t.fmt = (int)(t.fmt * 2); return t; }
double Tex_mix(float f, Tex x, double d, Tex y, int i, Tex z) { return f + Tex_sum(x) * 10 + d * 100 + Tex_sum(y) * 1000 + i * 10000 + Tex_sum(z) * 100000; }
Img Img_make(int s) { Img t; t.data = (void *)(intptr_t)(s + 1); t.w = (int)(s + 2); t.h = (int)(s + 3); t.m = (int)(s + 4); t.f = (int)(s + 5); return t; }
double Img_sum(Img t) { return (double)(intptr_t)t.data + (double)t.w + (double)t.h + (double)t.m + (double)t.f; }
Img Img_twice(Img t) { t.data = (void *)((intptr_t)t.data * 2); t.w = (int)(t.w * 2); t.h = (int)(t.h * 2); t.m = (int)(t.m * 2); t.f = (int)(t.f * 2); return t; }
double Img_mix(float f, Img x, double d, Img y, int i, Img z) { return f + Img_sum(x) * 10 + d * 100 + Img_sum(y) * 1000 + i * 10000 + Img_sum(z) * 100000; }
Cam2 Cam2_make(int s) { Cam2 t; t.a = (float)(s + 1); t.b = (float)(s + 2); t.c = (float)(s + 3); t.d = (float)(s + 4); t.e = (float)(s + 5); t.f = (float)(s + 6); return t; }
double Cam2_sum(Cam2 t) { return (double)t.a + (double)t.b + (double)t.c + (double)t.d + (double)t.e + (double)t.f; }
Cam2 Cam2_twice(Cam2 t) { t.a = (float)(t.a * 2); t.b = (float)(t.b * 2); t.c = (float)(t.c * 2); t.d = (float)(t.d * 2); t.e = (float)(t.e * 2); t.f = (float)(t.f * 2); return t; }
double Cam2_mix(float f, Cam2 x, double d, Cam2 y, int i, Cam2 z) { return f + Cam2_sum(x) * 10 + d * 100 + Cam2_sum(y) * 1000 + i * 10000 + Cam2_sum(z) * 100000; }
Coll Coll_make(int s) { Coll t; t.hit = (bool)(s + 1); t.dist = (float)(s + 2); t.p[0] = (float)(s + 3); t.p[1] = (float)(s + 4); t.p[2] = (float)(s + 5); t.n[0] = (float)(s + 6); t.n[1] = (float)(s + 7); t.n[2] = (float)(s + 8); return t; }
double Coll_sum(Coll t) { return (double)t.hit + (double)t.dist + (double)t.p[0] + (double)t.p[1] + (double)t.p[2] + (double)t.n[0] + (double)t.n[1] + (double)t.n[2]; }
Coll Coll_twice(Coll t) { t.hit = (bool)(t.hit * 2); t.dist = (float)(t.dist * 2); t.p[0] = (float)(t.p[0] * 2); t.p[1] = (float)(t.p[1] * 2); t.p[2] = (float)(t.p[2] * 2); t.n[0] = (float)(t.n[0] * 2); t.n[1] = (float)(t.n[1] * 2); t.n[2] = (float)(t.n[2] * 2); return t; }
double Coll_mix(float f, Coll x, double d, Coll y, int i, Coll z) { return f + Coll_sum(x) * 10 + d * 100 + Coll_sum(y) * 1000 + i * 10000 + Coll_sum(z) * 100000; }
IF IF_make(int s) { IF t; t.a = (int)(s + 1); t.b = (float)(s + 2); return t; }
double IF_sum(IF t) { return (double)t.a + (double)t.b; }
IF IF_twice(IF t) { t.a = (int)(t.a * 2); t.b = (float)(t.b * 2); return t; }
double IF_mix(float f, IF x, double d, IF y, int i, IF z) { return f + IF_sum(x) * 10 + d * 100 + IF_sum(y) * 1000 + i * 10000 + IF_sum(z) * 100000; }
D2 D2_make(int s) { D2 t; t.a = (double)(s + 1); t.b = (double)(s + 2); return t; }
double D2_sum(D2 t) { return (double)t.a + (double)t.b; }
D2 D2_twice(D2 t) { t.a = (double)(t.a * 2); t.b = (double)(t.b * 2); return t; }
double D2_mix(float f, D2 x, double d, D2 y, int i, D2 z) { return f + D2_sum(x) * 10 + d * 100 + D2_sum(y) * 1000 + i * 10000 + D2_sum(z) * 100000; }
L2 L2_make(int s) { L2 t; t.a = (long)(s + 1); t.b = (long)(s + 2); return t; }
double L2_sum(L2 t) { return (double)t.a + (double)t.b; }
L2 L2_twice(L2 t) { t.a = (long)(t.a * 2); t.b = (long)(t.b * 2); return t; }
double L2_mix(float f, L2 x, double d, L2 y, int i, L2 z) { return f + L2_sum(x) * 10 + d * 100 + L2_sum(y) * 1000 + i * 10000 + L2_sum(z) * 100000; }
F1 F1_make(int s) { F1 t; t.a = (float)(s + 1); return t; }
double F1_sum(F1 t) { return (double)t.a; }
F1 F1_twice(F1 t) { t.a = (float)(t.a * 2); return t; }
double F1_mix(float f, F1 x, double d, F1 y, int i, F1 z) { return f + F1_sum(x) * 10 + d * 100 + F1_sum(y) * 1000 + i * 10000 + F1_sum(z) * 100000; }
C1 C1_make(int s) { C1 t; t.c = (unsigned char)(s + 1); return t; }
double C1_sum(C1 t) { return (double)t.c; }
C1 C1_twice(C1 t) { t.c = (unsigned char)(t.c * 2); return t; }
double C1_mix(float f, C1 x, double d, C1 y, int i, C1 z) { return f + C1_sum(x) * 10 + d * 100 + C1_sum(y) * 1000 + i * 10000 + C1_sum(z) * 100000; }
S1 S1_make(int s) { S1 t; t.s = (short)(s + 1); return t; }
double S1_sum(S1 t) { return (double)t.s; }
S1 S1_twice(S1 t) { t.s = (short)(t.s * 2); return t; }
double S1_mix(float f, S1 x, double d, S1 y, int i, S1 z) { return f + S1_sum(x) * 10 + d * 100 + S1_sum(y) * 1000 + i * 10000 + S1_sum(z) * 100000; }
PII PII_make(int s) { PII t; t.p = (void *)(intptr_t)(s + 1); t.a = (int)(s + 2); t.b = (int)(s + 3); return t; }
double PII_sum(PII t) { return (double)(intptr_t)t.p + (double)t.a + (double)t.b; }
PII PII_twice(PII t) { t.p = (void *)((intptr_t)t.p * 2); t.a = (int)(t.a * 2); t.b = (int)(t.b * 2); return t; }
double PII_mix(float f, PII x, double d, PII y, int i, PII z) { return f + PII_sum(x) * 10 + d * 100 + PII_sum(y) * 1000 + i * 10000 + PII_sum(z) * 100000; }
F5 F5_make(int s) { F5 t; t.a = (float)(s + 1); t.b = (float)(s + 2); t.c = (float)(s + 3); t.d = (float)(s + 4); t.e = (float)(s + 5); return t; }
double F5_sum(F5 t) { return (double)t.a + (double)t.b + (double)t.c + (double)t.d + (double)t.e; }
F5 F5_twice(F5 t) { t.a = (float)(t.a * 2); t.b = (float)(t.b * 2); t.c = (float)(t.c * 2); t.d = (float)(t.d * 2); t.e = (float)(t.e * 2); return t; }
double F5_mix(float f, F5 x, double d, F5 y, int i, F5 z) { return f + F5_sum(x) * 10 + d * 100 + F5_sum(y) * 1000 + i * 10000 + F5_sum(z) * 100000; }
Mix3 Mix3_make(int s) { Mix3 t; t.c = (char)(s + 1); t.d = (double)(s + 2); t.s = (short)(s + 3); return t; }
double Mix3_sum(Mix3 t) { return (double)t.c + (double)t.d + (double)t.s; }
Mix3 Mix3_twice(Mix3 t) { t.c = (char)(t.c * 2); t.d = (double)(t.d * 2); t.s = (short)(t.s * 2); return t; }
double Mix3_mix(float f, Mix3 x, double d, Mix3 y, int i, Mix3 z) { return f + Mix3_sum(x) * 10 + d * 100 + Mix3_sum(y) * 1000 + i * 10000 + Mix3_sum(z) * 100000; }
double many(Rect a, Rect b, Rect c, Rect d, V2 e, Rect f) { return Rect_sum(a) + 2 * Rect_sum(b) + 3 * Rect_sum(c) + 4 * Rect_sum(d) + 5 * V2_sum(e) + 6 * Rect_sum(f); }
double manyi(PII a, PII b, PII c, PII d) { return PII_sum(a) + 2 * PII_sum(b) + 3 * PII_sum(c) + 4 * PII_sum(d); }
bool cb_not(bool b) { return !b; }
bool cb_pos(int x) { return x > 0; }
double manyl(long a, L2 b, long c, L2 d, long e, L2 f, long g) { return a + L2_sum(b) * 2 + c * 3 + L2_sum(d) * 4 + e * 5 + L2_sum(f) * 6 + g * 7; }
