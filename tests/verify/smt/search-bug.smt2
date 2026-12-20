; Binary search with hi := mid: only the measure fails (the loop may not end).
; REQUIRES: z3
; RUN: z3 %s | FileCheck %s

(set-option :produce-models true)
(set-logic ALL)
(define-fun int32 ((x Int)) Bool (and (<= (- 2147483648) x) (<= x 2147483647)))
; Pascal's div truncates toward zero; SMT-LIB's does not (rule A1)
(define-fun pas_div ((a Int) (b Int)) Int
  (ite (>= a 0) (div a b) (- (div (- a) b))))

(declare-const A.len Int)
(declare-const A (Array Int Int))
(declare-const Key Int)
(assert (and (<= 0 A.len) (<= A.len 2147483647) (int32 Key)))
; requires: sorted
(assert (forall ((i Int) (j Int))
  (=> (and (<= 0 i) (<= i j) (< j A.len)) (<= (select A i) (select A j)))))
(define-fun inv ((lo Int) (hi Int)) Bool
  (and (<= 0 lo) (<= hi (- A.len 1)) (<= lo (+ hi 1))
       (forall ((i Int))
         (=> (and (<= 0 i) (< i A.len) (= (select A i) Key))
             (and (<= lo i) (<= i hi))))))

(push 1)
(echo "invariant on entry")
(assert (not (inv 0 (- A.len 1))))
(check-sat)
(pop 1)

; an arbitrary iteration
(declare-const lo Int)
(declare-const hi Int)
(assert (and (int32 lo) (int32 hi) (inv lo hi)))

(push 1)
(echo "after the loop Key is nowhere")
(assert (not (<= lo hi)))
(assert (not (forall ((i Int)) (=> (and (<= 0 i) (< i A.len)) (not (= (select A i) Key))))))
(check-sat)
(pop 1)

(assert (<= lo hi)) ; inside the loop
(define-fun mid () Int (+ lo (pas_div (- hi lo) 2)))

(push 1)
(echo "A[mid] in range")
(assert (not (and (<= 0 mid) (< mid A.len))))
(check-sat)
(pop 1)

(push 1)
(echo "hi := mid keeps the invariant")
(assert (> (select A mid) Key))
(assert (not (inv lo mid)))
(check-sat)
(pop 1)

(push 1)
(echo "hi := mid gets closer to the end")
(assert (> (select A mid) Key))
(assert (not (< (+ (- mid lo) 1) (+ (- hi lo) 1))))
(check-sat)
(pop 1)

; CHECK: invariant on entry
; CHECK-NEXT: {{^unsat$}}
; CHECK: after the loop Key is nowhere
; CHECK-NEXT: {{^unsat$}}
; CHECK: A[mid] in range
; CHECK-NEXT: {{^unsat$}}
; CHECK: hi := mid keeps the invariant
; CHECK-NEXT: {{^unsat$}}
; CHECK: hi := mid gets closer to the end
; CHECK-NEXT: {{^sat$}}

; (cvc5 cannot always find the model under a quantifier: never "unsat")
; CVC5: invariant on entry
; CVC5-NEXT: {{^unsat$}}
; CVC5: after the loop Key is nowhere
; CVC5-NEXT: {{^unsat$}}
; CVC5: A[mid] in range
; CVC5-NEXT: {{^unsat$}}
; CVC5: hi := mid keeps the invariant
; CVC5-NEXT: {{^unsat$}}
; CVC5: hi := mid gets closer to the end
; CVC5-NEXT: {{^(sat|unknown)$}}
