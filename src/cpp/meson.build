project('lang_bench_cpp', 'cpp',
  default_options: [
    'cpp_std=c++23',
    'buildtype=release',
    'optimization=3',
    'b_lto=true',
    'b_ndebug=true',
    'warning_level=2',
  ]
)

cxx = meson.get_compiler('cpp')
use_clang = get_option('use_clang')
threads_dep = dependency('threads')
omp_dep = dependency('openmp')
jemalloc_dep = cxx.find_library('jemalloc', required: false)

base_cpp_args = [
  '-march=native',
  '-mtune=native',
  '-fno-math-errno',
  '-fno-trapping-math',
  '-ffp-contract=fast',
  '-funroll-loops',
  '-fno-plt',
  '-fomit-frame-pointer',
  '-falign-functions=32',
  '-fno-exceptions',
  '-fno-rtti',
]

base_link_args = []
if use_clang
  base_cpp_args += ['-fvectorize', '-fslp-vectorize']
  base_link_args += ['-fuse-ld=lld']
else
  base_cpp_args += ['-fipa-pta', '-falign-loops=32']
endif

executable('cold_start', 'cold_start.cpp', cpp_args: base_cpp_args, link_args: base_link_args)
executable('nbody', 'nbody.cpp', cpp_args: base_cpp_args, link_args: base_link_args)
executable('sieve', 'sieve.cpp', cpp_args: base_cpp_args, link_args: base_link_args)
executable('matmul', 'matmul.cpp', cpp_args: base_cpp_args, link_args: base_link_args, dependencies: [omp_dep])
executable('binary_trees', 'binary_trees.cpp', cpp_args: base_cpp_args, link_args: base_link_args)
executable('json_parse', 'json_parse.cpp', cpp_args: base_cpp_args, link_args: base_link_args, dependencies: [jemalloc_dep])
executable('hashmap_churn', 'hashmap_churn.cpp', cpp_args: base_cpp_args, link_args: base_link_args, dependencies: [jemalloc_dep])
executable('mandelbrot_mt', 'mandelbrot_mt.cpp', cpp_args: base_cpp_args, link_args: base_link_args, dependencies: [omp_dep])
executable('http_echo', 'http_echo.cpp', cpp_args: base_cpp_args, link_args: base_link_args, dependencies: [threads_dep, jemalloc_dep])
