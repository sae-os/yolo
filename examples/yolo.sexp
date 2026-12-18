(yolo
  (format 1)

  ; These commands belong to the distribution.
  (suite "build"
    (command "make" "build"))
  (suite "integration"
    (command "make" "check"))
  (suite "boot"
    (command "make" "boot-test"))
  (suite "network"
    (command "make" "net-test")))
