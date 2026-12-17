use bumpalo::Bump;
use lang_bench_rust::{now_instant, print_timings};

struct Node<'a> {
    left: Option<&'a Node<'a>>,
    right: Option<&'a Node<'a>>,
}

fn make_tree<'a>(arena: &'a Bump, depth: i32) -> &'a Node<'a> {
    if depth > 0 {
        let left = make_tree(arena, depth - 1);
        let right = make_tree(arena, depth - 1);
        arena.alloc(Node { left: Some(left), right: Some(right) })
    } else {
        arena.alloc(Node { left: None, right: None })
    }
}

fn check_tree(n: &Node<'_>) -> i64 {
    match (n.left, n.right) {
        (Some(l), Some(r)) => 1 + check_tree(l) + check_tree(r),
        _ => 1,
    }
}

fn run_binary_trees(mut max_depth: i32) -> i64 {
    let min_depth = 4;
    if max_depth < min_depth + 2 { max_depth = min_depth + 2; }
    let stretch_depth = max_depth + 1;

    let mut total = {
        let stretch_arena = Bump::with_capacity(((1usize << (stretch_depth + 1)) - 1) * std::mem::size_of::<Node>());
        check_tree(make_tree(&stretch_arena, stretch_depth))
    };

    let long_arena = Bump::with_capacity(((1usize << (max_depth + 1)) - 1) * std::mem::size_of::<Node>());
    let long_lived = make_tree(&long_arena, max_depth);

    let mut scratch = Bump::with_capacity(((1usize << (max_depth + 1)) - 1) * std::mem::size_of::<Node>());
    let mut depth = min_depth;
    while depth <= max_depth {
        let iterations = 1 << (max_depth - depth + min_depth);
        let mut sum = 0i64;
        for _ in 0..iterations {
            scratch.reset();
            sum += check_tree(make_tree(&scratch, depth));
        }
        total += sum;
        depth += 2;
    }

    total += check_tree(long_lived);
    total
}

fn main() {
    let args: Vec<String> = std::env::args().collect();
    let (mut warmup, mut iters, mut depth) = (2usize, 5usize, 21i32);
    let mut i = 1;
    while i < args.len() {
        match args[i].as_str() {
            "--warmup" => { warmup = args[i + 1].parse().unwrap(); i += 2; }
            "--iters" => { iters = args[i + 1].parse().unwrap(); i += 2; }
            "--depth" => { depth = args[i + 1].parse().unwrap(); i += 2; }
            _ => i += 1,
        }
    }
    let mut w_ns = Vec::with_capacity(warmup);
    let mut i_ns = Vec::with_capacity(iters);
    let mut total = 0i64;
    for _ in 0..warmup {
        let t0 = now_instant();
        total = run_binary_trees(depth);
        w_ns.push(t0.elapsed().as_nanos());
    }
    for _ in 0..iters {
        let t0 = now_instant();
        total = run_binary_trees(depth);
        i_ns.push(t0.elapsed().as_nanos());
    }
    print_timings(&format!("{total}"), &w_ns, &i_ns);
}
