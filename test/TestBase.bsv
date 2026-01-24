import "BDPI" function Action test_failure();
import "BDPI" function Action test_failure_with_code(Int#(32) code);
import "BDPI" function Action test_success();

interface Test;
endinterface