package com.lse.domain;

import static org.junit.jupiter.api.Assertions.assertTrue;

import org.junit.jupiter.api.Test;

/**
 * Partially covers {@link UncoveredDomainService} so JaCoCo generates execution data but leaves
 * branches uncovered, proving the 90% domain branch gate fails the build (LSE-72).
 */
class UncoveredDomainServiceTest {

  @Test
  void coversOnlyPositiveBranch() {
    UncoveredDomainService service = new UncoveredDomainService();
    assertTrue(service.isEligible(1));
  }
}
