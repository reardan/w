# A product module that imports the test runner: every program that
# imports it would become a test runner. wmeta check reports it.
import lib.testing


int app_answer():
	return 42
