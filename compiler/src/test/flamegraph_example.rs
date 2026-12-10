use flamegraph;

#[test]
fn test_with_flamegraph() {
    // Start flamegraph profiling
    let _guard = flamegraph::start_flamegraph().unwrap();
    
    // Your test code here
    // This will be profiled and included in the flamegraph
    for i in 0..1000 {
        // Simulate some work
        let _result = (0..100).map(|x| x * x).collect::<Vec<_>>();
    }
    
    // The guard is automatically dropped here, which stops profiling
    // and generates the flamegraph
}

#[test]
fn another_test_with_flamegraph() {
    let _guard = flamegraph::start_flamegraph().unwrap();
    
    // More test code
    let mut sum = 0;
    for i in 0..10000 {
        sum += i;
    }
    assert_eq!(sum, 49995000);
} 