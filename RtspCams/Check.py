# Copyright (c) 2026 Radhakrishna Giduthuri
# SPDX-License-Identifier: MIT
# Independent reference calculations, not a UIKit test
scenes=[(3840,1080),(1920,1080),(1440,1080),(1080,1080),(608,1080),(2458,1080),(3297,1080)]
n=0
for W,H in scenes:
  for w,h in [(390,844),(844,390),(375,667),(667,375),(430,932),(932,430)]:
    fit,fill=sorted((w/W,h/H))
    assert W*fit<=w+.001 and H*fit<=h+.001
    assert abs(fill*H-h)<.001 or abs(fill*W-w)<.001
    for scale in [fit,fill,2*fill,4*fill]:
        for length,span in [(W*scale,w),(H*scale,h)]:
            for p in [0,.25,.5,.75,1]:
                o=max(0,min(length-span,p*length-span/2))
                assert 0<=o<=max(0,length-span)
                if length>=span:
                    center=(o+span/2)/length
                    assert abs(center-max(span/2/length,min(1-span/2/length,p)))<1e-6
                n+=1
print(f'{len(scenes)} scene shapes x 6 viewport sizes, {n} axis cases passed')
