# HDR Pipeline · Principles

1. Native HDR presentation is 10-bit P010; proxy output must be justified by the active mechanism.
2. Do not blend two raw decoded frames and call the result motion-compensated interpolation.
3. Proxy luma conversion must use the inverse of the attached transfer model before bit-depth reduction.
4. Chroma must be copied per component; interleaved Cb/Cr requires a two-sample step.
5. Transfer metadata describes image tonality; it is not a complete color-space conversion.
6. Near-static HDR text must not alternate between proxy and native output.
7. Static bypass needs hysteresis to avoid flicker at the threshold.
8. Validate HDR and SDR separately; an HDR fix must not regress SDR.
9. Screenshots are evidence only when build, crop, and display conditions are recorded.
