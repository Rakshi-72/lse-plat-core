package com.lse.domain;

/**
 * Deliberately uncovered domain class to prove the JaCoCo domain branch gate fails the build
 * (LSE-72). No test exercises the branch below, so branch coverage is 0% and the 90% gate must
 * fail.
 */
public final class UncoveredDomainService {

  public boolean isEligible(int value) {
    if (value > 0) {
      return true;
    }
    return false;
  }

  public static final class UncoveredNestedDomainService {

    public boolean isEligible(int value) {
      if (value > 0) {
        return true;
      }
      return false;
    }
  }
}
