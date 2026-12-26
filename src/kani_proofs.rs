//! Pruebas simbólicas Kani sobre el motor de lógica difusa, guardas de seguridad
//! del agente reactivo y operaciones numéricas de SmartPot-AI.

use crate::domain::Parameter;
use crate::engine::agent::{decide, Facts, Predictions};
use crate::engine::diagnosis::{ParameterDiagnosis, Severity, Status};
use crate::engine::fuzzy;
use crate::numeric;

const ALL_ACTUATORS: &[&str] = &[
    "WATER_PUMP",
    "UV_LIGHT",
    "FAN",
    "HUMIDIFIER",
    "PH_DOSER",
    "NUTRIENT_DOSER",
];

fn any_status() -> Status {
    match kani::any::<u8>() % 4 {
        0 => Status::Low,
        1 => Status::Optimal,
        2 => Status::High,
        _ => Status::Rest,
    }
}

fn any_severity() -> Severity {
    match kani::any::<u8>() % 3 {
        0 => Severity::Ok,
        1 => Severity::Warning,
        _ => Severity::Critical,
    }
}

#[kani::proof]
fn prove_fuzzy_trapezoid_bounded_and_panic_free() {
    let x: f64 = kani::any();
    kani::assume(x.is_finite() && x.abs() <= 1e6);
    let degree = fuzzy::trapezoid(x, 0.0, 0.25, 0.4, 0.7);
    assert!(degree.is_finite());
    assert!((0.0..=1.0).contains(&degree));
}

#[kani::proof]
#[kani::unwind(6)]
fn prove_fuzzy_memberships_bounded_and_partition_positive() {
    // Prueba simbólica sobre las cuatro pertenencias trapezoidales: cada grado cae en [0, 1] y su suma es > 0,
    // lo que garantiza que la combinación convexa en `parameter_health` siempre queda en [10, 100].
    let ticks: i16 = kani::any();
    let dev = f64::from(ticks) * 0.01;
    let degrees = fuzzy::memberships(dev);
    let mut sum = 0.0;
    for d in degrees {
        assert!(d.is_finite());
        assert!((0.0..=1.0).contains(&d));
        sum += d;
    }
    assert!(sum > 0.0);
}

#[kani::proof]
#[kani::unwind(8)]
fn prove_fuzzy_parameter_health_regime_boundaries() {
    // Cubre simbólicamente cada frontera y punto medio de los 4 conjuntos difusos y el rango saturado.
    let dev = match kani::any::<u8>() % 16 {
        0 => -10.0,
        1 => 0.0,
        2 => 0.125,
        3 => 0.25,
        4 => 0.325,
        5 => 0.4,
        6 => 0.55,
        7 => 0.7,
        8 => 0.8,
        9 => 0.9,
        10 => 1.05,
        11 => 1.2,
        12 => 2.5,
        13 => 100.0,
        14 => 1e6,
        _ => 1e9,
    };
    let score = fuzzy::parameter_health(dev);
    assert!(score.is_finite());
    assert!((10.0..=100.0).contains(&score));
}

#[kani::proof]
#[kani::unwind(8)]
fn prove_numeric_sign_and_pairwise_sum_panic_free() {
    let x: f64 = kani::any();
    let s = numeric::sign(x);
    assert!(s == -1.0 || s == 0.0 || s == 1.0);
    let arr: [f64; 4] = kani::any();
    for v in arr {
        // Las lecturas físicas válidas son finitas; se evita `Inf + (-Inf)` en la suma IEEE 754.
        kani::assume(v.is_finite() && v.abs() <= 1e12);
    }
    let total = numeric::pairwise_sum(&arr);
    assert!(total.is_finite());
}

#[kani::proof]
#[kani::unwind(16)]
fn prove_agent_nighttime_rest_never_activates_uv_light() {
    let light_diag = ParameterDiagnosis {
        parameter: Parameter::Brightness,
        value: 0.0,
        status: any_status(),
        severity: any_severity(),
        deviation: 1.0,
        message: String::new(),
        recommendation: None,
    };

    let actions = decide(
        &[light_diag],
        Predictions::default(),
        Facts::default(),
        ALL_ACTUATORS,
        true,
        &[],
    );
    // De 22:00 a 06:00 jamás se propone encender la luz UV, incluso ante diagnóstico incoherente.
    for act in &actions {
        assert!(!(act.actuator == "UV_LIGHT" && act.action == "ACTIVATE"));
    }
}

#[kani::proof]
#[kani::unwind(16)]
fn prove_agent_zero_ph_prediction_never_activates_ph_doser() {
    let ph_diag = ParameterDiagnosis {
        parameter: Parameter::Ph,
        value: 8.5,
        status: any_status(),
        severity: any_severity(),
        deviation: 1.5,
        message: String::new(),
        recommendation: None,
    };

    let actions = decide(
        &[ph_diag],
        Predictions {
            ventilation: None,
            ph_correction: Some(0.0),
        },
        Facts::default(),
        ALL_ACTUATORS,
        kani::any(),
        &[],
    );
    // `Some(0.0)` expresa explícitamente que el modelo no ve corrección necesaria: no dosificar.
    for act in &actions {
        assert!(!(act.actuator == "PH_DOSER" && act.action == "ACTIVATE"));
    }
}

#[kani::proof]
#[kani::unwind(16)]
fn prove_agent_sensor_fault_blocks_all_actions() {
    let diag = ParameterDiagnosis {
        parameter: Parameter::SoilMoisture,
        value: 5.0,
        status: any_status(),
        severity: any_severity(),
        deviation: 2.0,
        message: String::new(),
        recommendation: None,
    };

    let actions = decide(
        &[diag],
        Predictions::default(),
        Facts {
            sensor_fault: true,
            ..Facts::default()
        },
        ALL_ACTUATORS,
        false,
        &[],
    );
    assert!(actions.is_empty());
}
