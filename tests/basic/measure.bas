REM MyNOS BASIC: the measures of doc/decisions/basic.md (the quota, Esc)
REM basic -p /usr/local/pkg/basic/tests/measure.bas
PRINT "loop of 100000 FOR: ";
t = TIMER : FOR i = 1 TO 100000 : NEXT : PRINT TIMER - t
PRINT "3^20958 (10000 digits): ";
t = TIMER : x = 3 ^ 20958 : PRINT TIMER - t
PRINT "its decimals, STR$: ";
t = TIMER : s$ = STR$(x) : PRINT TIMER - t; " "; LEN(s$)
PRINT "y * y (5000 digits each): ";
t = TIMER : y = 3 ^ 10479 : z = y * y : PRINT TIMER - t
PRINT "x / (x + 1): a fraction at the quota: ";
t = TIMER : f = x / (x + 1) : PRINT TIMER - t
PRINT "f + 1/3: ";
t = TIMER : g = f + 1 / 3 : PRINT TIMER - t
PRINT "h * h + 1/7, h of 5000 digits: ";
t = TIMER : h = y / (y + 1) : h2 = h * h + 1 / 7 : PRINT TIMER - t
PRINT "its 1000 decimals: ";
DIGITS 1000 : t = TIMER : s$ = STR$(h2) : PRINT TIMER - t
PRINT "x = x * x + 1/3, its slowest step: ";
x = 1 : worst = 0
FOR i = 1 TO 14
  t0 = TIMER : x = x * x + 1 / 3 : d = TIMER - t0
  IF d > worst THEN worst = d
NEXT
PRINT worst
PRINT "a GOSUB and RETURN, 10000 times: ";
t = TIMER : FOR i = 1 TO 10000 : GOSUB nothing : NEXT : PRINT TIMER - t
PRINT "a FUNCTION call, 10000 times: ";
t = TIMER : FOR i = 1 TO 10000 : q = SQUARE(i) : NEXT : PRINT TIMER - t
END
nothing: RETURN
FUNCTION SQUARE(n)
  RETURN n * n
END FUNCTION
