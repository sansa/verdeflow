# The statistics behind the request ranking, ported line by line from the UI
# (apps/ui/src/stats.ts) so the PDF reports and the pages show the same
# numbers: mean, sample SD, the 95% CI of the mean (Student t), Welch's
# comparison of two means, the median, and robust (MAD) outliers.
module RankingStats
  module_function

  def mean(xs) = xs.empty? ? nil : xs.sum.to_f / xs.size

  def sd(xs)
    return nil if xs.size < 2

    m = mean(xs)
    Math.sqrt(xs.sum { |x| (x - m)**2 } / (xs.size - 1))
  end

  # log Γ(x) (Lanczos), for the incomplete beta function.
  def log_gamma(x)
    c = [ 76.1800917294715, -86.5053203294168, 24.0140982408309, -1.23173957245015, 0.00120865097386618, -0.000005395239384953 ]
    y = x
    t = x + 5.5 - (x + 0.5) * Math.log(x + 5.5)
    ser = 1.00000000019001
    c.each { |k| ser += k / (y += 1) }
    -t + Math.log((2.506628274631 * ser) / x)
  end

  # Regularized incomplete beta I_x(a, b) (continued fraction, Numerical Recipes).
  def incomplete_beta(x, a, b)
    return 0.0 if x <= 0
    return 1.0 if x >= 1

    front = Math.exp(log_gamma(a + b) - log_gamma(a) - log_gamma(b) + a * Math.log(x) + b * Math.log(1 - x))
    cf = lambda do |aa, bb, xx|
      tiny = ->(v) { v.abs < 1e-30 ? 1e-30 : v }
      c = 1.0
      d = 1.0 / tiny.call(1 - ((aa + bb) * xx) / (aa + 1))
      h = d
      (1..200).each do |m|
        m2 = 2 * m
        num = (m * (bb - m) * xx) / ((aa + m2 - 1) * (aa + m2))
        d = 1.0 / tiny.call(1 + num * d)
        c = tiny.call(1 + num / c)
        h *= d * c
        num = (-(aa + m) * (aa + bb + m) * xx) / ((aa + m2) * (aa + m2 + 1))
        d = 1.0 / tiny.call(1 + num * d)
        c = tiny.call(1 + num / c)
        del = d * c
        h *= del
        break if (del - 1).abs < 1e-12
      end
      h
    end
    x < (a + 1) / (a + b + 2) ? (front * cf.call(a, b, x)) / a : 1 - (front * cf.call(b, a, 1 - x)) / b
  end

  # Student t cumulative distribution P(T <= t) with df degrees of freedom.
  def t_cdf(t, df)
    tail = 0.5 * incomplete_beta(df / (df + t * t), df / 2.0, 0.5)
    t >= 0 ? 1 - tail : tail
  end

  # The t value with P(T <= t) = p (bisection; p in (0.5, 1)).
  def t_quantile(p, df)
    lo = 0.0
    hi = 1e4
    200.times do
      mid = (lo + hi) / 2
      t_cdf(mid, df) < p ? lo = mid : hi = mid
    end
    (lo + hi) / 2
  end

  # n, mean, sample SD, and the 95% CI half-width of the mean.
  def summarize(xs)
    s = sd(xs)
    { n: xs.size, mean: mean(xs), sd: s, ci95: s && t_quantile(0.975, xs.size - 1) * (s / Math.sqrt(xs.size)) }
  end

  # Welch's comparison of means: b − a with its 95% CI and two-sided p.
  def welch(a, b)
    return nil if a.size < 2 || b.size < 2

    ma = mean(a)
    mb = mean(b)
    va = sd(a)**2 / a.size
    vb = sd(b)**2 / b.size
    se = Math.sqrt(va + vb)
    diff = mb - ma
    if se.zero?
      return { diff: diff, lo: diff, hi: diff, df: a.size + b.size - 2, p: diff.zero? ? 1.0 : 0.0 }
    end

    df = (va + vb)**2 / ((va**2) / (a.size - 1) + (vb**2) / (b.size - 1))
    half = t_quantile(0.975, df) * se
    { diff: diff, lo: diff - half, hi: diff + half, df: df, p: 2 * (1 - t_cdf((diff / se).abs, df)) }
  end

  def median(xs)
    return nil if xs.empty?

    s = xs.sort
    mid = s.size / 2
    s.size.odd? ? s[mid] : (s[mid - 1] + s[mid]) / 2.0
  end

  # Indices of runs more than k robust SDs (1.4826 × MAD) from the median; none
  # with fewer than 4 runs or a MAD of 0.
  def outlier_indices(xs, k = 3)
    return [] if xs.size < 4

    m = median(xs)
    mad = median(xs.map { |x| (x - m).abs })
    return [] if mad.zero?

    scale = 1.4826 * mad
    xs.each_index.select { |i| (xs[i] - m).abs > k * scale }
  end
end
