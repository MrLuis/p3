; The definitions the encoder uses for Pascal operators.
; REQUIRES: z3
; RUN: z3 %s | FileCheck %s

(set-option :produce-models true)
(set-logic ALL)
(define-fun int32 ((x Int)) Bool (and (<= (- 2147483648) x) (<= x 2147483647)))
; Pascal's div truncates toward zero; SMT-LIB's does not (rule A1)
(define-fun pas_div ((a Int) (b Int)) Int
  (ite (>= a 0) (div a b) (- (div (- a) b))))
; tp and objfpc: the sign of the dividend (A2); ISO: never negative (A3),
; which for a positive divisor is SMT-LIB's own mod
(define-fun pas_mod ((a Int) (b Int)) Int (- a (* b (pas_div a b))))
; {$Q-} and unchecked: two's complement (A7)
(define-fun wrap32 ((x Int)) Int
  (- (mod (+ x 2147483648) 4294967296) 2147483648))
; shr is logical, on the widened value, the count modulo 32 (A8, A9)
(define-fun shr32 ((x (_ BitVec 32)) (n (_ BitVec 32))) (_ BitVec 32)
  (bvlshr x (bvand n #x0000001f)))

(push 1)
(echo "A1 -7 div 2 = -3")
(assert (not (= (pas_div (- 7) 2) (- 3))))
(check-sat)
(pop 1)

(push 1)
(echo "A1 7 div -2 = -3")
(assert (not (= (pas_div 7 (- 2)) (- 3))))
(check-sat)
(pop 1)

(push 1)
(echo "A2 -7 mod 2 = -1")
(assert (not (= (pas_mod (- 7) 2) (- 1))))
(check-sat)
(pop 1)

(push 1)
(echo "A2 7 mod -2 = 1")
(assert (not (= (pas_mod 7 (- 2)) 1)))
(check-sat)
(pop 1)

(push 1)
(echo "A3 ISO -7 mod 2 = 1")
(assert (not (= (mod (- 7) 2) 1)))
(check-sat)
(pop 1)

(push 1)
(echo "A5 Low(Integer) div -1 does not fit")
(assert (not (not (int32 (pas_div (- 2147483648) (- 1))))))
(check-sat)
(pop 1)

(push 1)
(echo "A7 maxint + 1 wraps")
(assert (not (= (wrap32 (+ 2147483647 1)) (- 2147483648))))
(check-sat)
(pop 1)

(push 1)
(echo "A8 -7 shr 1 = 2147483644")
(assert (not (= (shr32 #xfffffff9 #x00000001) #x7ffffffc)))
(check-sat)
(pop 1)

(push 1)
(echo "A9 a count of 33 shifts by 1")
(assert (not (= (shr32 #x00000004 #x00000021) #x00000002)))
(check-sat)
(pop 1)

; CHECK: A1 -7 div 2 = -3
; CHECK-NEXT: {{^unsat$}}
; CHECK: A1 7 div -2 = -3
; CHECK-NEXT: {{^unsat$}}
; CHECK: A2 -7 mod 2 = -1
; CHECK-NEXT: {{^unsat$}}
; CHECK: A2 7 mod -2 = 1
; CHECK-NEXT: {{^unsat$}}
; CHECK: A3 ISO -7 mod 2 = 1
; CHECK-NEXT: {{^unsat$}}
; CHECK: A5 Low(Integer) div -1 does not fit
; CHECK-NEXT: {{^unsat$}}
; CHECK: A7 maxint + 1 wraps
; CHECK-NEXT: {{^unsat$}}
; CHECK: A8 -7 shr 1 = 2147483644
; CHECK-NEXT: {{^unsat$}}
; CHECK: A9 a count of 33 shifts by 1
; CHECK-NEXT: {{^unsat$}}
