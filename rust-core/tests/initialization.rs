//! Logging is process-global. Run each initial condition in a fresh process.
use amt_manager_core::api;
use std::{process::Command, sync::Barrier};

#[test]
fn initialize_with_and_without_host_logging() {
    const MODE: &str = "AMT_INIT_TEST_MODE";
    let Ok(mode) = std::env::var(MODE) else {
        for mode in ["fresh", "host"] {
            let status = Command::new(std::env::current_exe().unwrap())
                .env(MODE, mode)
                .arg("--exact")
                .arg("initialize_with_and_without_host_logging")
                .status()
                .unwrap();
            assert!(status.success(), "{mode}");
        }
        return;
    };
    if mode == "host" {
        env_logger::Builder::new()
            .filter_level(log::LevelFilter::Warn)
            .try_init()
            .unwrap();
    }
    let start = Barrier::new(8);
    std::thread::scope(|scope| {
        for _ in 0..8 {
            scope.spawn(|| {
                start.wait();
                api::init_amf().unwrap();
                api::init_amf().unwrap();
            });
        }
    });
    api::init_amf().unwrap();
    if mode == "host" {
        assert_eq!(log::max_level(), log::LevelFilter::Warn);
    }
    // Closing an absent handle is idempotent and needs no network or hardware.
    api::kvm_close(u64::MAX).unwrap();
}
