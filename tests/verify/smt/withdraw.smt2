; A contract: the second ensures is too strong, on purpose.
; REQUIRES: z3
; RUN: z3 %s | FileCheck %s

(set-option :produce-models true)
(set-logic ALL)
(define-fun int32 ((x Int)) Bool (and (<= (- 2147483648) x) (<= x 2147483647)))

(declare-const Balance.0 Int)
(declare-const Amount.0 Int)
(assert (int32 Balance.0))
(assert (int32 Amount.0))
; requires (Amount > 0) and (Amount <= Balance)
(assert (and (> Amount.0 0) (<= Amount.0 Balance.0)))

(push 1)
(echo "overflow of Balance - Amount")
(assert (not (int32 (- Balance.0 Amount.0))))
(check-sat)
(pop 1)
(declare-const Balance.1 Int)
(assert (= Balance.1 (- Balance.0 Amount.0)))

(push 1)
(echo "ensures Balance = old(Balance) - Amount")
(assert (not (= Balance.1 (- Balance.0 Amount.0))))
(check-sat)
(pop 1)

(push 1)
(echo "ensures Balance > 0")
(assert (not (> Balance.1 0)))
(check-sat)
(get-value (Balance.0 Amount.0 Balance.1))
(pop 1)

; CHECK: overflow of Balance - Amount
; CHECK-NEXT: {{^unsat$}}
; CHECK: ensures Balance = old(Balance) - Amount
; CHECK-NEXT: {{^unsat$}}
; CHECK: ensures Balance > 0
; CHECK-NEXT: {{^sat$}}
