project('lang_bench_c', 'c',
  default_options: [
    'c_std=gnu11',
    'buildtype=release',
    'optimization=3',
    'b_lto=true',
    'b_ndebug=true',
    'warning_level=2',
  ]
)

cc = meson.get_compiler('c')
use_clang = get_option('use_clang')
m_dep = cc.find_library('m', required: true)
threads_dep = dependency('threads')
omp_dep = dependency('openmp')
jemalloc_dep = cc.find_library('jemalloc', required: false)

base_c_args = [
  '-march=native',
  '-mtune=native',
  '-fno-math-errno',
  '-fno-trapping-math',
  '-ffp-contract=fast',
  '-funroll-loops',
  '-fno-plt',
  '-fomit-frame-pointer',
  '-falign-functions=32',
]

base_link_args = []
if use_clang
  base_c_args += ['-fvectorize', '-fslp-vectorize']
  base_link_args += ['-fuse-ld=lld']
else
  base_c_args += ['-fipa-pta', '-falign-loops=32']
  if cc.has_argument('-fgraphite-identity')
    base_c_args += ['-fgraphite-identity', '-floop-nest-optimize']
  endif
endif

executable('cold_start', 'cold_start.c',
  c_args: base_c_args,
  link_args: base_link_args,
)

executable('nbody', 'nbody.c',
  c_args: base_c_args,
  link_args: base_link_args,
  dependencies: [m_dep],
)

executable('sieve', 'sieve.c',
  c_args: base_c_args,
  link_args: base_link_args,
  dependencies: [m_dep],
)

executable('matmul', 'matmul.c',
  c_args: base_c_args,
  link_args: base_link_args,
  dependencies: [m_dep, omp_dep],
)

executable('binary_trees', 'binary_trees.c',
  c_args: base_c_args,
  link_args: base_link_args,
)

executable('json_parse', 'json_parse.c',
  c_args: base_c_args,
  link_args: base_link_args,
  dependencies: [m_dep, jemalloc_dep],
)

executable('hashmap_churn', 'hashmap_churn.c',
  c_args: base_c_args,
  link_args: base_link_args,
  dependencies: [jemalloc_dep],
)

executable('mandelbrot_mt', 'mandelbrot_mt.c',
  c_args: base_c_args,
  link_args: base_link_args,
  dependencies: [omp_dep],
)

executable('http_echo', 'http_echo.c',
  c_args: base_c_args,
  link_args: base_link_args,
  dependencies: [threads_dep, jemalloc_dep],
)
