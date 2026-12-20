; No annotations: the classic midpoint overflows, the other does not.
; REQUIRES: z3
; RUN: z3 %s | FileCheck %s

(set-option :produce-models true)
(set-logic ALL)
(define-fun int32 ((x Int)) Bool (and (<= (- 2147483648) x) (<= x 2147483647)))
; Pascal's div truncates toward zero; SMT-LIB's does not (rule A1)
(define-fun pas_div ((a Int) (b Int)) Int
  (ite (>= a 0) (div a b) (- (div (- a) b))))

(declare-const lo Int)
(declare-const hi Int)
(assert (and (int32 lo) (int32 hi) (<= 0 lo) (<= lo hi)))

(push 1)
(echo "(lo + hi) div 2: lo + hi fits")
(assert (not (int32 (+ lo hi))))
(check-sat)
(get-value (lo hi))
(pop 1)

(push 1)
(echo "lo + (hi - lo) div 2: nothing overflows")
(assert (not (and (int32 (- hi lo)) (int32 (+ lo (pas_div (- hi lo) 2))))))
(check-sat)
(pop 1)

; CHECK: (lo + hi) div 2: lo + hi fits
; CHECK-NEXT: {{^sat$}}
; CHECK: lo + (hi - lo) div 2: nothing overflows
; CHECK-NEXT: {{^unsat$}}
