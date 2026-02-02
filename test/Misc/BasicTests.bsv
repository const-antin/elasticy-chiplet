import StmtFSM::*;
import TestBase::*;

// Pattern for creating basic tests in bluespec.
// If the test is expected to fail, add [expect_failure] to the module declaration.
// It is possible to change the default timeout of the test by adding [timeout_minutes=10] to the module declaration.
// Every test has to inherit from the Test interface to be run by the test runner.

// [expect_failure]
module mkTestFailure(Test);
    mkAutoFSM(
        seq
            $display("Hello, world!");
            test_failure();
        endseq
    );
endmodule

// [timeout_minutes=1]
module mkTestSuccess(Test);
    mkAutoFSM(
        seq 
            $display("Hello, world!");
            test_success();
        endseq 
    );
endmodule 

// [expect_failure]
module mkTestFailureWithCode(Test);
    mkAutoFSM(
        seq 
            $display("Hello, world!");
            test_failure_with_code(1);
        endseq 
    );
endmodule 