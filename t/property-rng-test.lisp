(in-package #:cl-weave/test)

(defun property-rng-sequence (seed limit count)
  (let ((rng (cl-weave::make-property-rng-from-seed seed)))
    (loop repeat count
          collect (cl-weave::property-random-below rng limit))))

(defun property-rng-missing-pairs (seed limit calls)
  "Number of ordered (v_i, v_i+1) pairs over [0, LIMIT)^2 never seen in CALLS calls."
  (let ((seen (make-array (* limit limit) :element-type 'bit :initial-element 0))
        (rng (cl-weave::make-property-rng-from-seed seed))
        (previous nil))
    (loop repeat calls
          do (let ((value (cl-weave::property-random-below rng limit)))
               (when previous
                 (setf (sbit seen (+ (* previous limit) value)) 1))
               (setf previous value)))
    (count 0 seen)))

(defun property-rng-parity-counts (seed limit count)
  "Return (values SAME-PARITY-PAIRS DIFFERENT-PARITY-PAIRS) over COUNT adjacent pairs."
  (let ((values (property-rng-sequence seed limit (1+ count)))
        (same 0)
        (different 0))
    (loop for (a b) on values
          while b
          do (if (eq (evenp a) (evenp b)) (incf same) (incf different)))
    (values same different)))

(defun property-rng-high-low-counts (seed limit count)
  "Return (values BELOW-HALF AT-OR-ABOVE-HALF OUT-OF-RANGE BEYOND-2^64)."
  (let ((below 0) (above 0) (out-of-range 0) (beyond-word 0))
    (dolist (value (property-rng-sequence seed limit count))
      (unless (<= 0 value (1- limit)) (incf out-of-range))
      (if (< (* 2 value) limit) (incf below) (incf above))
      (when (>= value (expt 2 64)) (incf beyond-word)))
    (values below above out-of-range beyond-word)))

;;; Every one of the M = LIMIT^2 ordered pairs must show up. For independent
;;; uniform draws each pair is missed with probability (1 - 1/M)^N <= exp(-N/M),
;;; so the chance that any pair is missing is at most M * exp(-N/M). The call
;;; count below is 32 * M, which bounds that by M * exp(-32), about 8e-10 even
;;; for LIMIT = 256 (M = 65536). The seed is fixed, so the outcome is
;;; deterministic; the bound shows it is not a lucky seed.
(defun property-rng-pair-call-count (limit)
  (* 32 limit limit))

(describe "property RNG low-bit quality"
  (it "produces every ordered adjacent pair for power-of-two and other limits"
    (dolist (seed '(8675309 42))
      (dolist (limit '(2 3 4 6 8 64 100 256))
        (expect (list seed limit
                      (property-rng-missing-pairs
                       seed limit (property-rng-pair-call-count limit)))
                :to-equal (list seed limit 0)))))

  (it "does not lock the parity of consecutive outputs"
    (dolist (seed '(8675309 42))
      (dolist (limit '(2 4 6 8 64 100 256))
        (multiple-value-bind (same different)
            (property-rng-parity-counts seed limit 4000)
          (expect (list seed limit (> same 1000) (> different 1000))
                  :to-equal (list seed limit t t))))))

  (it "is deterministic for a seed and varies across seeds"
    (dolist (limit '(2 256 1000003))
      (expect (property-rng-sequence 8675309 limit 200)
              :to-equal (property-rng-sequence 8675309 limit 200))
      (expect (property-rng-sequence 8675309 limit 200)
              :not :to-equal (property-rng-sequence 8675310 limit 200)))))

(describe "property RNG seeds"
  (it "keeps seeds that differ only above bit 31 apart"
    (let ((seeds (list 0 (expt 2 31) (expt 2 32) (expt 2 40) (expt 2 63)))
          (limit (expt 2 64)))
      (expect (length (remove-duplicates
                       (mapcar (lambda (seed)
                                 (first (property-rng-sequence seed limit 1)))
                               seeds)))
              :to-be (length seeds))))

  (it "treats a negative seed like its absolute value"
    (expect (property-rng-sequence -8675309 1000 50)
            :to-equal (property-rng-sequence 8675309 1000 50))))

(describe "property RNG large ranges"
  (it "stays within [0, limit) and reaches both halves of limits above 2^31"
    (dolist (limit (list (1+ (expt 2 31)) (expt 2 32) (expt 2 40)
                         (expt 2 64) (1+ (expt 2 64))))
      (multiple-value-bind (below above out-of-range)
          (property-rng-high-low-counts 8675309 limit 2000)
        (expect (list limit out-of-range (> below 500) (> above 500))
                :to-equal (list limit 0 t t)))))

  (it "keeps a bignum limit in range and reaches past one 64-bit word"
    (let ((limit (+ (expt 2 100) 7)))
      (multiple-value-bind (below above out-of-range beyond-word)
          (property-rng-high-low-counts 8675309 limit 2000)
        (expect out-of-range :to-be 0)
        (expect (> below 500) :to-be-truthy)
        (expect (> above 500) :to-be-truthy)
        ;; Only 2^64 of the 2^100 + 7 values fit in one word, so nearly every
        ;; draw must exceed 2^64.
        (expect (> beyond-word 1900) :to-be-truthy))))

  (it "rejects a non-positive limit"
    (let ((rng (cl-weave::make-property-rng-from-seed 8675309)))
      (expect (lambda () (cl-weave::property-random-below rng 0))
              :to-throw "random limit must be positive"))))

(describe "property RNG gen-integer over wide ranges"
  (it "covers the whole range and does not lock low bits"
    (dolist (max '(16777215 16777216))
      (let* ((generator (gen-integer :min 0 :max max))
             (rng (cl-weave::make-property-rng-from-seed 8675309))
             (values (loop repeat 4000
                           collect (funcall (cl-weave::property-generator-produce
                                             generator)
                                            rng)))
             (low-pairs (make-array 16 :element-type 'bit :initial-element 0)))
        (expect (every (lambda (value) (<= 0 value max)) values) :to-be-truthy)
        (expect (count-if (lambda (value) (< value (floor max 2))) values)
                :to-satisfy (lambda (n) (< 1000 n 3000)))
        (loop for (a b) on values
              while b
              do (setf (sbit low-pairs (+ (* 4 (logand a 3)) (logand b 3))) 1))
        (expect (count 0 low-pairs) :to-be 0)))))
